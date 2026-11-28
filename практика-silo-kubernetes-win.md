# Практика 1 · Windows: Silo переживает отказ узла Kubernetes

Развернёшь четыре Pod Silo с отдельными томами. Остановишь один рабочий узел и проверишь, что старый объект читается с той же SHA-256, а новый записывается до возврата узла.

## 1. Подготовь Windows и создай кластер

Запусти Docker Desktop в режиме **Linux containers**. Открой Windows PowerShell 5.1 или PowerShell 7 в распакованной папке `lab-silo-warp` (например, открой папку в Проводнике, введи `powershell` в адресной строке и нажми Enter). WSL-терминал и Git Bash для этого гайда не нужны.

```powershell
Get-Location
Get-Item .\silo-4-nodes.yaml, .\warp-run.ps1, .\monitoring\kustomization.yaml
docker version
kubectl version --client
```

Ожидай три файла, `Client` и `Server` от Docker и версию `kubectl`. Если `kubectl` не найден, создай кластер ниже, открой новое окно PowerShell и проверь снова. Если команда по-прежнему отсутствует, установи её по [инструкции Kubernetes для Windows](https://kubernetes.io/docs/tasks/tools/install-kubectl-windows/).

В Docker Desktop открой **Kubernetes → Create cluster**, выбери **kind**, **4 узла**, версию `1.33.12`, если она доступна, и **Show system containers (advanced)**. Если `kind` недоступен, проверь **Settings → General → Use containerd for pulling and storing images**. Нажми **Create** и дождись окончания `Starting Kubernetes cluster`. Если подходящий кластер уже поднят, пересоздавать его не нужно.

```powershell
docker context show
kubectl config get-contexts
kubectl --context=docker-desktop get nodes -o wide
kubectl --context=docker-desktop get storageclass standard
```

Ожидай контекст `docker-desktop` у Kubernetes, четыре узла `Ready` (один `control-plane`, три рабочих) и класс `standard` с `rancher.io/local-path` и `WaitForFirstConsumer`.

## 2. Запусти Silo

```powershell
Select-String -Path .\silo-4-nodes.yaml -Pattern 'replicas:|podAntiAffinity:|tolerations:|volumeClaimTemplates:|EC:2'
kubectl --context=docker-desktop create namespace silo-lab --save-config
kubectl --context=docker-desktop -n silo-lab create secret generic silo-credentials --from-literal=MINIO_ROOT_USER=labadmin --from-literal=MINIO_ROOT_PASSWORD=lab-password-2026
kubectl --context=docker-desktop apply -f .\silo-4-nodes.yaml
kubectl --context=docker-desktop -n silo-lab rollout status statefulset/silo --timeout=300s
kubectl --context=docker-desktop -n silo-lab wait --for=condition=Ready pod/s3-client --timeout=180s
kubectl --context=docker-desktop -n silo-lab get pods -o wide
kubectl --context=docker-desktop -n silo-lab get pvc
```

Ожидай четыре Pod `silo-*` с `1/1` на разных узлах и четыре PVC `Bound`. Один из серверов размещается на `control-plane` благодаря `toleration`; там же закреплён `s3-client`. Правило `podAntiAffinity` разводит серверы по узлам. Silo распределяет данные по четырём томам (`EC:2`); для записи нужно три доступных диска. Для запросов используем общий адрес `silo-s3:9000`.

## 3. Загрузи контрольный объект

В PowerShell (**окно 1**) запусти:

```powershell
kubectl --context=docker-desktop -n silo-lab exec -it s3-client -- sh
```

Ты внутри Linux-контейнера. Следующий блок вставляй **в открывшийся `sh`**, а не в новое окно PowerShell:

```sh
cd /tmp &&
timeout 90 sh -c 'until mcli alias set lab http://silo-s3:9000 "$MINIO_ROOT_USER" "$MINIO_ROOT_PASSWORD"; do sleep 3; done' &&
mcli admin info lab &&
mcli mb --ignore-existing lab/lab-files &&
printf 'saved before the outage\n' > before.txt &&
mcli cp before.txt lab/lab-files/before.txt &&
sha256sum before.txt
```

Ожидай `4 drives online, 0 drives offline, EC:2` и сумму `bdde8624638b2f95fd5010e6416a7d487a47fde50305bb92adce11389d18b7cb`. `Server not initialized yet` при первом обращении допустимо: команда ждёт до 90 секунд. Если суммы нет, пока не останавливай узел. Окно 1 оставь открытым.

**Перед отказом:** пройди разделы 1–2 [инструкции по мониторингу для Windows](мониторинг-silo-win.md) в отдельном окне PowerShell. В Grafana должны быть четыре готовые реплики и две успешные S3-проверки.

## 4. Останови один рабочий узел

В **новом окне PowerShell (окно 2)**:

```powershell
kubectl --context=docker-desktop -n silo-lab get pods -l app=silo -o wide
docker ps --format '{{.Names}} {{.Image}}'
$Node = 'desktop-worker'
kubectl --context=docker-desktop get node $Node
```

Если имя отличается, измени только присваивание `$Node`. Проверь, что на этом узле есть Pod Silo, в Docker есть контейнер с этим именем, а в `ROLES` у узла **нет** `control-plane`. Затем в том же окне:

```powershell
docker stop $Node
kubectl --context=docker-desktop get node $Node --watch
```

Когда увидишь `NotReady`, нажми **Ctrl+C** и проверь:

```powershell
docker inspect --format '{{.State.Status}}' $Node
```

Ожидай `exited`. Это останавливает один узел, а не весь Kubernetes.

## 5. Проверь S3 при отказе

Вернись в **окно 1**, где открыт `sh` внутри Pod:

```sh
mcli admin info lab
mcli cp lab/lab-files/before.txt downloaded-before.txt &&
sha256sum before.txt downloaded-before.txt &&
test "$(sha256sum < before.txt)" = "$(sha256sum < downloaded-before.txt)" &&
printf 'OK: checksum matches\n'

printf 'saved during the outage\n' > during.txt
mcli cp during.txt lab/lab-files/during.txt &&
mcli cp lab/lab-files/during.txt downloaded-during.txt &&
test "$(sha256sum < during.txt)" = "$(sha256sum < downloaded-during.txt)" &&
printf 'OK: write and read succeeded during outage\n'
```

Ожидай три доступных диска, две одинаковые SHA-256 и два `OK`. Если запрос попал в момент переключения, повтори блок после того, как узел стал `NotReady`. В **окне 2** снова запусти `docker inspect --format '{{.State.Status}}' $Node` — до окончания проверки должно быть `exited`. Сохрани скриншот Grafana: узел недоступен, три реплики готовы, S3-пробы дают свежие результаты.

Для проверки повтора запроса выполни внутри `sh`:

```sh
mcli cp during.txt lab/lab-files/during.txt
mcli ls lab/lab-files
```

В списке один `during.txt`: повтор PUT с тем же ключом и байтами не создаёт второй видимый объект в этом бакете без версионирования.

## 6. Верни узел и приготовь стенд к лабе 2

В **окне 2**:

```powershell
docker start $Node
kubectl --context=docker-desktop wait --for=condition=Ready "node/$Node" --timeout=180s
kubectl --context=docker-desktop -n silo-lab rollout status statefulset/silo --timeout=180s
kubectl --context=docker-desktop -n silo-lab get sts silo
```

Ожидай `4/4`. В **окне 1** внутри `sh`:

```sh
timeout 90 sh -c 'until mcli cp lab/lab-files/during.txt downloaded-after-recovery.txt; do sleep 3; done' &&
test "$(sha256sum < during.txt)" = "$(sha256sum < downloaded-after-recovery.txt)" &&
printf 'OK: object is readable after recovery\n' &&
mcli admin info lab
```

Ожидай `OK` и четыре доступных диска. Для отчёта сохрани вывод Pod и PVC, доказательство отказа и успешных операций, а также скриншот Grafana. Выйди из клиента командой `exit`. Silo и мониторинг оставь для [лабы 2](практика-2-warp-win.md). Если здесь заканчиваешь, переходи к [уборке](практика-2-warp-win.md#7-удали-учебный-стенд).

Если установка не идёт дальше `Pending` или `ImagePullBackOff`, начни с `kubectl --context=docker-desktop -n silo-lab describe pod silo-0` и `kubectl --context=docker-desktop -n silo-lab get events --sort-by=.metadata.creationTimestamp`. При `Running`, но недоступном S3, проверь `kubectl --context=docker-desktop -n silo-lab logs silo-0 --tail=80`.
