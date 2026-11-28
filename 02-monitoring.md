# Практика 2. Мониторинг Silo в Grafana и Prometheus

На Windows используй [инструкцию для PowerShell](02-monitoring-win.md).

Открой эту инструкцию после [шага 4 практики 1](01-silo-kubernetes.md#4-запиши-исходный-объект), **до остановки рабочего узла**. Проверь, что загружен `lab-files/before.txt`: проба будет скачивать его и сверять SHA-256 с содержимым из инструкции.

## 1. Установи мониторинг

Из папки лабораторной, в отдельном терминале компьютера:

```bash
kubectl --context=docker-desktop apply -k monitoring
kubectl --context=docker-desktop -n monitoring rollout status daemonset/node-exporter --timeout=300s
kubectl --context=docker-desktop -n monitoring rollout status deployment/kube-state-metrics --timeout=300s
kubectl --context=docker-desktop -n monitoring rollout status deployment/prometheus --timeout=300s
kubectl --context=docker-desktop -n monitoring rollout status deployment/grafana --timeout=300s
kubectl --context=docker-desktop -n silo-lab rollout status deployment/s3-probe --timeout=300s
kubectl --context=docker-desktop -n monitoring get pods -o wide
kubectl --context=docker-desktop -n silo-lab exec deployment/s3-probe -c metrics -- wget -qO- http://localhost:8080/metrics
```

**Ожидаемый результат:** четыре Pod `node-exporter` в `Running`, по одному на каждом узле, остальные три компонента в `monitoring` тоже запущены. Последняя команда выводит `silo_probe_success{operation="read_existing"} 1` и `silo_probe_success{operation="write_readback"} 1`. Если пока `0`, повтори последнюю команду через несколько секунд. До отказа обе проверки должны пройти. Node Exporter — это `DaemonSet` с `toleration` для `control-plane`. Prometheus опрашивает экспортёры раз в пять секунд; `kube-state-metrics` даёт отдельный взгляд на состояние объектов Kubernetes. Grafana, Prometheus, `kube-state-metrics` и S3-проба закреплены на `control-plane`, чтобы пережить остановку рабочего узла.

S3-проба обращается к общему `silo-s3:9000`: скачивает `before.txt`, затем записывает и скачивает `_monitoring/probe.txt`. Это один служебный ключ; проба его перезаписывает, поэтому число объектов не растёт. В выводе основной лабы после включения мониторинга появится дополнительный префикс `_monitoring/`.

## 2. Открой интерфейс Grafana

В отдельном терминале запусти и оставь команду работающей:

```bash
kubectl --context=docker-desktop -n monitoring port-forward svc/grafana 3000:3000
```

Открой **[Grafana → Silo Lab — отказ рабочего узла](http://localhost:3000/d/silo-lab)**. Учебный логин: `labadmin`, пароль: `grafana-lab-2026`. Дашборд уже настроен; его также можно найти в **Dashboards → Silo Lab**. Если порт 3000 занят, используй `3001:3000` и открой `http://localhost:3001/d/silo-lab`.

| Раздел | Какие графики увидишь |
|---|---|
| **Узлы** | Доступность `node-exporter` по каждому узлу, `Ready` из Kubernetes, CPU, память, входящий и исходящий трафик `eth0`, скорость чтения и записи блочных устройств. |
| **Реплики Silo** | Сколько реплик задано и сколько готовы; состояние каждого Pod с именем его узла. |
| **Проверка S3** | Успех скачивания исходного объекта, успех записи с последующим чтением и сверкой SHA-256, длительность цикла и возраст последнего результата. |

В Docker Desktop узлы работают внутри одной Linux-VM. CPU, память и часть дисковых метрик могут быть одинаковыми у разных узлов: это общие ресурсы. Для отказа смотри прежде всего на `up`, `Ready` и операции S3. Если линии `0/1` накладываются, щёлкни по имени конкретного узла в легенде, чтобы выделить его.

Когда в Grafana видны четыре готовые реплики и две успешные S3-проверки, вернись к [остановке узла в практике 1](01-silo-kubernetes.md#5-останови-один-рабочий-узел). Дашборд оставь открытым: шаг 3 ниже поможет прочитать графики во время отказа.

### Дополнительно: Node Exporter Full

Чтобы увидеть больше системных метрик, импортируй готовый [Node Exporter Full (ID `1860`)](https://grafana.com/grafana/dashboards/1860-node-exporter-full/):

1. В Grafana открой **Dashboards → New → Import**.
2. Введи `1860` и нажми **Load**. Если Grafana не может загрузить дашборд по ID, скачай JSON на странице дашборда и загрузи его через **Upload dashboard JSON file**.
3. Выбери источник **Prometheus** и нажми **Import**. В фильтрах выбери `job = node`, затем нужный узел (`instance`).

Там удобно разбирать нагрузку, файловые системы, сеть и процессы. Некоторые панели могут быть пустыми: например, метрики systemd не собираются, потому что узлы этого стенда не предоставляют системную шину D-Bus. Для эксперимента с отказом используй дашборд **Silo Lab**: там на одной шкале видны и Kubernetes, и результат проверки S3.

## 3. Поймай отказ на графиках

1. Выбери **Last 15 minutes**, обновление **5s**. Дождись четырёх узлов `Ready`, четырёх готовых реплик и двух значений `1` в разделе **Проверка S3**.
2. Останови **один рабочий узел** по шагу 5 основной лабы. Засеки, когда `node-exporter` перестал отвечать и когда `Ready` стал `0`: это разные события.
3. Дождись **трёх готовых реплик**. Проверь, что S3-проба продолжает выдавать **свежие** результаты. Краткая задержка или сбой во время переключения возможны; важный результат — успешные чтение и запись **после обнаружения сбоя, пока узел выключен**. Сделай скриншот и выполни ручную проверку из шага 6.
4. Верни узел по шагу 7. Отметь возврат к четырём готовым репликам. В отчёте ответь: **почему `up=0` у `node-exporter` и `S3=1` могут быть верны одновременно?**

В контрольном прогоне на `kind` 1.33.12 после остановки `desktop-worker` Prometheus зарегистрировал `up=0` и `Ready=0` для этого узла, а число готовых реплик Silo снизилось с 4 до 3. Обе S3-проверки успешно завершили новый цикл, пока контейнер узла оставался выключенным. После запуска узла число готовых реплик снова стало 4.

### Если Grafana показывает No data

Открой [Prometheus Targets](http://localhost:9090/targets) через отдельный терминал:

```bash
kubectl --context=docker-desktop -n monitoring port-forward svc/prometheus 9090:9090
```

До отказа ожидаются четыре цели `node`, одна `kube-state-metrics` и одна `s3-probe`. Если `s3-probe` поднялась, но чтение равно `0`, проверь точное содержимое `before.txt`. Логи пробника: `kubectl --context=docker-desktop -n silo-lab logs deployment/s3-probe -c probe --tail=30`. Prometheus хранит историю в `emptyDir`, поэтому при пересоздании его Pod графики начнут заполняться заново.

Когда закончишь эксперимент и вернёшь узел, переходи к [практике 3 — Warp](03-warp.md), оставив Silo и мониторинг запущенными.

## Уборка

[Удаление стенда в конце практики 3](03-warp.md#7-удали-учебный-стенд) убирает и мониторинг, и Silo. Используй тот же раздел, если решил закончить без Warp.
