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

В Docker Desktop открой **Settings → Kubernetes** (или **Kubernetes → Create cluster**). Включи Kubernetes, выбери **kind**, **4 узла** и версию `1.33.12`, если она доступна. Обязательно включи **Show system containers (advanced)**: без этой настройки команды `docker ps`, `docker stop` и `docker start` не смогут работать с контейнерами узлов в этой практике. Если `kind` недоступен, проверь **Settings → General → Use containerd for pulling and storing images**.

Если нужной версии нет или кластер застрял на `Starting control-plane` с ошибкой `failed to init node with kubeadm`, проверь версию cgroup в PowerShell:

```powershell
docker info --format '{{.CgroupVersion}}'
```

Если вывод `1`, выбирай `1.33.12` или доступную версию `1.34.x`: [начиная с Kubernetes 1.35, kubelet по умолчанию не запускается на cgroup v1](https://kubernetes.io/docs/concepts/architecture/cgroups/#deprecation-of-cgroup-v1). На Windows-стенде это проявилось при запуске `1.36.1`. Если в списке есть только `1.35` и новее, для стандартной конфигурации сначала нужен Docker Desktop с cgroup v2: после обновления WSL и перезапуска Docker Desktop проверь командой выше, что вывод `2`, прежде чем повторять создание кластера.

Нажми **Apply / Create** и дождись окончания `Starting Kubernetes cluster`. Если подходящий кластер уже поднят, пересоздавать его не нужно.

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

### Проверь, что именно запустилось

```powershell
kubectl --context=docker-desktop -n silo-lab get sts silo -o 'custom-columns=NAME:.metadata.name,DESIRED:.spec.replicas,CREATED:.status.replicas,READY:.status.readyReplicas'
kubectl --context=docker-desktop -n silo-lab get pods -l app=silo -o wide
kubectl --context=docker-desktop -n silo-lab get pvc
kubectl --context=docker-desktop -n silo-lab describe sts silo
```

Сравни `DESIRED`, `CREATED` и `READY`: сначала по 4. В списке Pod сверь имена `silo-0`…`silo-3` и колонку `NODE`, а в списке PVC найди `data-silo-0`…`data-silo-3`: у каждого Pod свой том. В `describe` посмотри `Args` и `Events`: `silo-{0...3}.silo-peer…:9000/data` разворачивается в четыре адреса, по которым серверы находят друг друга, а события `SuccessfulCreate` показывают создание Pod и PVC. `podManagementPolicy: Parallel` позволяет создавать Pod, не дожидаясь готовности предыдущего.

Когда отключишь узел, повтори первую команду: `DESIRED` останется 4, а `READY` после обнаружения отказа снизится до 3. Это взгляд Kubernetes. На следующем шаге `mcli admin info lab` покажет взгляд Silo: какие диски доступны хранилищу. Четыре Pod не означают четыре полные копии объекта: `EC:2` распределяет данные и чётность по дискам.

### Открой веб-консоль Silo

В отдельном окне PowerShell запусти проброс порта и оставь его открытым:

```powershell
kubectl --context=docker-desktop -n silo-lab port-forward sts/silo 9001:9001
```

Открой [http://localhost:9001](http://localhost:9001). Учебный логин — `labadmin`, пароль — `lab-password-2026`. После следующего шага найди в консоли бакет `lab-files` и объект `before.txt`. Если локальный порт `9001` занят, замени `9001:9001` на `19001:9001` и открой [http://localhost:19001](http://localhost:19001).

Консоль работает с бакетами и объектами и показывает состояние самого хранилища. Число Pod задаётся в `StatefulSet`, а состав хранилища — в списке адресов Silo; менять только `replicas` для масштабирования этого стенда недостаточно. Если проброс оборвётся при остановке узла, запусти его снова: команда подключается к одному Pod. Для истории по узлам, готовности реплик и S3-проверкам используй [Grafana из практики 2](02-monitoring-win.md). Когда консоль больше не нужна, останови проброс клавишами **Ctrl+C**.

## 3. Загрузи контрольный объект

В PowerShell (**окно 1**) запусти:

```powershell
kubectl --context=docker-desktop -n silo-lab exec -it s3-client -- sh
```

Ты внутри Linux-контейнера. Следующий блок вставляй **в открывшийся `sh`**. Не оборачивай его в `sh -c "..."` из PowerShell: кавычки и подстановки могут быть обработаны ещё на стороне PowerShell, а переводы строк CRLF могут оставить лишний `\r` внутри команды.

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

**Перед отключением узла:** в отдельном окне PowerShell выполни шаги 1–2 [практики 2 — мониторинг](02-monitoring-win.md). Когда в Grafana появятся четыре готовые реплики и две успешные S3-проверки, вернись сюда и продолжай.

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

Ожидай три доступных диска, совпадение SHA-256 в каждой паре и два `OK`. Если запрос попал в момент переключения, повтори блок после того, как узел стал `NotReady`. В **окне 2** снова запусти `docker inspect --format '{{.State.Status}}' $Node` — до окончания проверки должно быть `exited`. В Grafana сразу после остановки узла S3-проба может кратковременно показать `0`. Дождись свежих результатов: узел недоступен, готовы три реплики, проверки чтения и записи снова показывают `1`. Подробнее — в [гайде по мониторингу](02-monitoring-win.md#2-открой-grafana).

Для проверки повтора запроса выполни внутри `sh`:

```sh
mcli cp during.txt lab/lab-files/during.txt
mcli ls lab/lab-files
```

В списке один `during.txt`: повтор PUT с тем же ключом и байтами не создаёт второй видимый объект в этом бакете без версионирования.

## 6. Верни узел и приготовь стенд к практике 3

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

Проверь, что появились `OK` и четыре доступных диска.

Выйди из клиента командой `exit`. Silo и мониторинг оставь запущенными для [практики 3 — Warp](03-warp-win.md). Если не запускаешь Warp, перейди сразу к [удалению стенда](03-warp-win.md#7-удали-учебный-стенд).

Если установка не идёт дальше `Pending` или `ImagePullBackOff`, начни с `kubectl --context=docker-desktop -n silo-lab describe pod silo-0` и `kubectl --context=docker-desktop -n silo-lab get events --sort-by=.metadata.creationTimestamp`. При `Running`, но недоступном S3, проверь `kubectl --context=docker-desktop -n silo-lab logs silo-0 --tail=80`.
