# Практика 1. Silo: отказ рабочего узла Kubernetes

**Цель:** развернуть четыре экземпляра Silo (S3-совместимый форк MinIO) на четырёх узлах `kind`. Затем остановить один рабочий узел и доказать, что заранее записанный объект не потерялся, а новый объект можно записать до восстановления узла.

Нужны Docker Desktop, терминал Bash или Zsh и **вся папка лабораторной**. На Windows используй [версию для PowerShell](01-silo-kubernetes-win.md). Для этой практики нужны [`silo-4-nodes.yaml`](silo-4-nodes.yaml), [инструкция по мониторингу](02-monitoring.md) и каталог `monitoring/`. Для практики 3 понадобится [`warp-run.sh`](warp-run.sh). Интернет нужен для первого скачивания образов. ИИ, внешние аккаунты и отдельная установка `kind`, Helm или S3-клиента не нужны.

Открой терминал в папке лабораторной и проверь, что видишь нужные файлы. Блоки команд копируй по одному; сообщения из примеров вывода вводить не надо.

```bash
pwd
ls silo-4-nodes.yaml warp-run.sh monitoring/kustomization.yaml
docker version
kubectl version --client
```

`ls` должен показать все три файла, а `docker version` — и `Client`, и `Server`. Если часть `Server` недоступна, запусти Docker Desktop. Если нет `kubectl`, установи его по [инструкции Kubernetes](https://kubernetes.io/docs/tasks/tools/install-kubectl/).

## 1. Создай кластер из четырёх узлов

1. Открой **Docker Desktop → Kubernetes → Create cluster**.
2. Выбери **Cluster type: kind**, **Node(s): 4**. Для стенда использовалась версия **1.33.12**. Если выбор `kind` недоступен, проверь **Settings → General → Use containerd for pulling and storing images**.
3. Включи **Show system containers (advanced)** — на шаге 5 понадобится увидеть контейнер рабочего узла через `docker ps`.
4. Нажми **Create**. Пока Docker Desktop показывает `Starting Kubernetes cluster`, дождись запуска. Это единственный обязательный шаг настройки кластера в UI. Если кластер `kind` на четырёх узлах уже создан, переходи к проверке. Затем выполни:

```bash
docker context show
kubectl config get-contexts
kubectl --context=docker-desktop get nodes -o wide
kubectl --context=docker-desktop get storageclass standard
```

**Что должно получиться:** команды Docker обращаются к Docker Desktop (на Mac обычно `desktop-linux`), в Kubernetes четыре узла в состоянии `Ready`: один `control-plane` и три рабочих (`ROLES` у них может показывать `<none>`). У StorageClass `standard` должны быть `PROVISIONER: rancher.io/local-path` и `VOLUMEBINDINGMODE: WaitForFirstConsumer`. Если это не так, проверь, что выбран именно `kind` в Docker Desktop, прежде чем применять манифест. Не пересоздавай кластер поверх чужой работы: смена числа узлов или версии удалит его текущие ресурсы.

## 2. Разберись, что именно настроено на четырёх репликах

Посмотри нужные строки манифеста, ничего не меняя:

```bash
grep -n -E 'replicas:|podAntiAffinity:|tolerations:|volumeClaimTemplates:|EC:2' silo-4-nodes.yaml
```

В выводе увидишь `replicas: 4`, правила размещения, настройку томов и `EC:2`. Второе вхождение `tolerations` относится к тестовому клиенту.

В [`silo-4-nodes.yaml`](silo-4-nodes.yaml) уже задана вся топология:

| Настройка | Что делает |
|---|---|
| `replicas: 4` | Создаёт Pod `silo-0` … `silo-3` с постоянными именами. Все четыре работают одновременно, отдельной «главной реплики» нет. |
| `podAntiAffinity` | Запрещает размещать два Pod Silo на одном узле. Если доступно три узла, четвёртый Pod не переедет к соседу. |
| `tolerations` | Разрешает Pod Silo размещаться и на управляющем узле. Он входит в общее число четырёх узлов. |
| `volumeClaimTemplates` | Создаёт отдельный PVC `data-silo-N` для каждого Pod. `standard` выделяет локальный том на узле, выбранном для этого Pod. |
| `silo-peer` и `http://silo-{0...3}…/data` | Дают всем экземплярам список одних и тех же четырёх дисков. Служебные DNS-имена доступны ещё до готовности Pod. |
| `MINIO_STORAGE_CLASS_STANDARD: EC:2` | На полностью доступном наборе Silo хранит две части данных и две части чётности. Для чтения уже записанного с этой схемой объекта достаточно двух доступных частей; для записи нужен кворум из трёх дисков. |
| `silo-s3` | Один адрес для клиента: `http://silo-s3:9000`. Kubernetes направляет запрос к одному из готовых Pod. |

**Настраивать конкретную реплику или вручную копировать файлы между томами не нужно.** Четыре Pod — это четыре участника одного хранилища. Kubernetes распределяет их по узлам, а Silo сам распределяет данные и части чётности по дискам.

## 3. Запусти хранилище

Создай отдельный namespace и учётную запись только для локальной лабораторной:

```bash
kubectl --context=docker-desktop create namespace silo-lab --save-config
kubectl --context=docker-desktop -n silo-lab create secret generic silo-credentials \
  --from-literal=MINIO_ROOT_USER=labadmin \
  --from-literal=MINIO_ROOT_PASSWORD=lab-password-2026
```

Примени манифест и дождись готовности:

```bash
kubectl --context=docker-desktop apply -f silo-4-nodes.yaml
kubectl --context=docker-desktop -n silo-lab rollout status statefulset/silo --timeout=300s
kubectl --context=docker-desktop -n silo-lab wait --for=condition=Ready pod/s3-client --timeout=180s
kubectl --context=docker-desktop -n silo-lab get pods -o wide
kubectl --context=docker-desktop -n silo-lab get pvc
```

**Что должно получиться:** четыре `silo-*` в `Running`, у каждого `READY` — `1/1` и четыре разных значения в столбце `NODE`. Все четыре PVC — `Bound`. Pod `s3-client` находится на управляющем узле и останется доступным при остановке любого рабочего узла.

### Проверь, что именно запустилось

```bash
kubectl --context=docker-desktop -n silo-lab get sts silo -o 'custom-columns=NAME:.metadata.name,DESIRED:.spec.replicas,CREATED:.status.replicas,READY:.status.readyReplicas'
kubectl --context=docker-desktop -n silo-lab get pods -l app=silo -o wide
kubectl --context=docker-desktop -n silo-lab get pvc
kubectl --context=docker-desktop -n silo-lab describe sts silo
```

Сравни `DESIRED`, `CREATED` и `READY`: сначала по 4. В списке Pod сверь имена `silo-0`…`silo-3` и колонку `NODE`, а в списке PVC найди `data-silo-0`…`data-silo-3`: у каждого Pod свой том. В `describe` посмотри `Args` и `Events`: `silo-{0...3}.silo-peer…:9000/data` разворачивается в четыре адреса, по которым серверы находят друг друга, а события `SuccessfulCreate` показывают создание Pod и PVC. `podManagementPolicy: Parallel` позволяет создавать Pod, не дожидаясь готовности предыдущего.

Когда отключишь узел, повтори первую команду: `DESIRED` останется 4, а `READY` после обнаружения отказа снизится до 3. Это взгляд Kubernetes. На следующем шаге `mcli admin info lab` покажет взгляд Silo: какие диски доступны хранилищу. Четыре Pod не означают четыре полные копии объекта: `EC:2` распределяет данные и чётность по дискам.

### Открой веб-консоль Silo

В отдельном терминале запусти проброс порта и оставь его открытым:

```bash
kubectl --context=docker-desktop -n silo-lab port-forward sts/silo 9001:9001
```

Открой [http://localhost:9001](http://localhost:9001). Учебный логин — `labadmin`, пароль — `lab-password-2026`. После следующего шага найди в консоли бакет `lab-files` и объект `before.txt`. Если локальный порт `9001` занят, замени `9001:9001` на `19001:9001` и открой [http://localhost:19001](http://localhost:19001).

Консоль работает с бакетами и объектами и показывает состояние самого хранилища. Число Pod задаётся в `StatefulSet`, а состав хранилища — в списке адресов Silo; менять только `replicas` для масштабирования этого стенда недостаточно. Если проброс оборвётся при остановке узла, запусти его снова: команда подключается к одному Pod. Для истории по узлам, готовности реплик и S3-проверкам используй [Grafana из практики 2](02-monitoring.md). Когда консоль больше не нужна, останови проброс клавишами **Ctrl+C**.

## 4. Запиши исходный объект

Открой оболочку внутри `s3-client`:

```bash
kubectl --context=docker-desktop -n silo-lab exec -it s3-client -- sh
```

Следующие команды выполняются **внутри Pod**. Они настраивают клиент на общий сервис, создают бакет и записывают файл:

```sh
cd /tmp &&
timeout 90 sh -c 'until mcli alias set lab http://silo-s3:9000 "$MINIO_ROOT_USER" "$MINIO_ROOT_PASSWORD"; do sleep 3; done' &&
mcli admin info lab &&
mcli mb --ignore-existing lab/lab-files &&
printf 'saved before the outage\n' > before.txt &&
mcli cp before.txt lab/lab-files/before.txt &&
sha256sum before.txt
```

Ожидай `Added lab successfully` (имя может выводиться в обратных кавычках), `4 drives online, 0 drives offline, EC:2` и сумму `bdde8624638b2f95fd5010e6416a7d487a47fde50305bb92adce11389d18b7cb`. Строка `Server not initialized yet` сразу после развёртывания допустима: команда повторяет проверку до 90 секунд. Если суммы нет, не отключай узел: проверь состояние Pod и логи ниже, затем повтори блок. Оставь эту оболочку открытой — это **терминал 1**. Файл `/tmp/before.txt` нужен для сравнения байтов после сбоя.

**Перед отключением узла:** открой [практику 2 — мониторинг](02-monitoring.md) и выполни шаги 1–2. Когда Grafana покажет четыре готовые реплики и две успешные S3-проверки, вернись сюда и отключи узел. На дашборде ты увидишь, как изменятся метрики узла, число готовых реплик и результаты S3-проверок.

## 5. Останови один рабочий узел

Открой **терминал 2** на своём компьютере (не внутри Pod). Проверь, что выбранный рабочий узел существует, на нём работает один из Pod `silo-*`, а имя контейнера совпадает с именем узла. Для приведённой ниже команды это `desktop-worker`. Если имя у тебя другое, укажи своё.

```bash
kubectl --context=docker-desktop -n silo-lab get pods -o wide
docker ps --format '{{.Names}}  {{.Image}}'
NODE=desktop-worker
kubectl --context=docker-desktop get node "$NODE"
docker stop "$NODE"
kubectl --context=docker-desktop get node "$NODE" --watch
```

Когда увидишь `NotReady`, нажми **Ctrl+C** — это остановит наблюдение, сам рабочий узел останется выключен. Проверь, что его контейнер остановлен (ожидаемый статус — `exited`):

```bash
docker inspect --format '{{.State.Status}}' "$NODE"
```

Если выбранный узел остановлен, переходи к шагу 6. Управляющий узел **не останавливай**: на нём работают API Kubernetes и тестовый клиент.

## 6. Проверь чтение и запись, пока узел выключен

Вернись в **терминал 1**, где открыта оболочка `s3-client`:

```sh
mcli admin info lab
mcli cp lab/lab-files/before.txt downloaded-before.txt && \
  sha256sum before.txt downloaded-before.txt && \
  test "$(sha256sum < before.txt)" = "$(sha256sum < downloaded-before.txt)" && \
  printf 'OK: SHA-256 исходного объекта совпадает\n'

printf 'saved during the outage\n' > during.txt
mcli cp during.txt lab/lab-files/during.txt && \
  mcli cp lab/lab-files/during.txt downloaded-during.txt && \
  test "$(sha256sum < during.txt)" = "$(sha256sum < downloaded-during.txt)" && \
  printf 'OK: новый объект записан и прочитан при отказе\n'
```

Затем в **терминале 2** повтори `docker inspect --format '{{.State.Status}}' "$NODE"`. Проверь, что ты получил оба сообщения `OK`, пока контейнер узла ещё был остановлен. В выводе `mcli admin info lab` видно состояние дисков, совпадение SHA-256 подтверждает целостность старого объекта, а запись и чтение `during.txt` — доступность записи.

Если первый запрос подвис сразу после остановки, дождись, когда Kubernetes увидит `NotReady`, и повтори проверку, пока узел ещё выключен. Начальная пауза обнаружения сбоя — часть эксперимента.

В контрольном прогоне на Docker Desktop `kind` 1.33.12 вывод был `1 node offline, 3 drives online, 1 drive offline, EC:2`. Старый объект прошёл проверку SHA-256, новый записался, прочитался и прошёл ту же проверку до запуска узла.

**Проверь повтор запроса:** пока узел выключен, повтори `mcli cp during.txt lab/lab-files/during.txt` с тем же содержимым и ключом. В новом бакете с выключенным версионированием останется один видимый объект `during.txt` с теми же байтами. Так ты проверишь итоговое состояние объекта. По нему нельзя узнать, сколько запросов обработал сервер.

## 7. Верни узел и проверь результат

**Терминал 2:**

```bash
docker start "$NODE"
kubectl --context=docker-desktop wait --for=condition=Ready node/"$NODE" --timeout=180s
kubectl --context=docker-desktop -n silo-lab rollout status statefulset/silo --timeout=180s
kubectl --context=docker-desktop -n silo-lab get pods -o wide
```

**Терминал 1:**

```sh
timeout 90 sh -c 'until mcli cp lab/lab-files/during.txt downloaded-after-recovery.txt; do sleep 3; done' &&
  test "$(sha256sum < during.txt)" = "$(sha256sum < downloaded-after-recovery.txt)" && \
  printf 'OK: объект доступен после возврата узла\n' &&
  mcli admin info lab &&
  mcli ls lab/lab-files
```

**Что должно получиться:** сообщение `OK`, снова четыре готовых Pod и четыре диска online, в бакете `before.txt` и `during.txt` (с мониторингом также будет `_monitoring/`). Сразу после возврата узла Pod может быть `Ready`, а Silo ещё не отдаёт объект. Поэтому скачивание повторяется до 90 секунд; если `OK` не появилось, проверь `mcli admin info lab` и логи Silo. Статус online показывает, что диски снова доступны; сам по себе он не доказывает, что все фоновые операции восстановления завершились.

## Если стенд не запускается

| Симптом | Проверка |
|---|---|
| Четвёртый Pod в `Pending` | `kubectl --context=docker-desktop -n silo-lab describe pod silo-3`. Проверь четыре `Ready` узла, их taints и события планировщика. |
| PVC не `Bound` | `kubectl --context=docker-desktop -n silo-lab get events --sort-by=.metadata.creationTimestamp`. Проверь `standard` и назначение Pod на узел. До назначения временный `Pending` у PVC ожидаем. |
| Pod `Running`, но `0/1` | `kubectl --context=docker-desktop -n silo-lab logs silo-0 --tail=80`. Проверь логи остальных экземпляров, доступность всех четырёх PVC и разрешение имён `silo-*`. |
| `ImagePullBackOff` | `kubectl --context=docker-desktop -n silo-lab describe pod silo-0`. Проверь доступ к Docker Hub и наличие указанного в YAML тега. |

## Уборка

После проверки выйди из оболочки клиента:

```bash
exit
```

Если идёшь дальше, оставь Silo и мониторинг запущенными и переходи к [практике 3 — Warp](03-warp.md). Если не запускаешь Warp, перейди сразу к [удалению стенда](03-warp.md#7-удали-учебный-стенд) и пропусти шаг с файлами Warp.

Четыре узла на одном компьютере проверяют отказ **одного узла**; они не защищают от потери всего компьютера или сброса Docker Desktop.

Источники: [Docker Desktop Kubernetes](https://docs.docker.com/desktop/use-desktop/kubernetes/) · [Silo: образ и S3-совместимость](https://github.com/pgsty/silo).
