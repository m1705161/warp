# Практика 2. Мониторинг Silo · Windows PowerShell

Открой отдельное окно PowerShell в папке `lab-silo-warp`. Начни после [загрузки `before.txt` в практике 1](01-silo-kubernetes-win.md#3-загрузи-контрольный-объект), пока все четыре узла работают.

## 1. Установи и проверь мониторинг

```powershell
kubectl --context=docker-desktop apply -k .\monitoring
kubectl --context=docker-desktop -n monitoring rollout status daemonset/node-exporter --timeout=300s
kubectl --context=docker-desktop -n monitoring rollout status deployment/kube-state-metrics --timeout=300s
kubectl --context=docker-desktop -n monitoring rollout status deployment/prometheus --timeout=300s
kubectl --context=docker-desktop -n monitoring rollout status deployment/grafana --timeout=300s
kubectl --context=docker-desktop -n silo-lab rollout status deployment/s3-probe --timeout=300s
kubectl --context=docker-desktop -n monitoring get pods -o wide
kubectl --context=docker-desktop -n silo-lab exec deployment/s3-probe -c metrics -- wget -qO- http://localhost:8080/metrics
```

Ожидай четыре `node-exporter` на разных узлах, включая `control-plane`. Последняя команда должна вывести две строки `silo_probe_success` со значением `1`: чтение исходного файла и запись с проверкой чтения. Если пока `0`, подожди несколько секунд и повтори последнюю команду. Prometheus, Grafana и S3-проба работают на `control-plane` и продолжат наблюдение при остановке рабочего узла.

## 2. Открой Grafana

В отдельном окне PowerShell оставь работающей команду:

```powershell
kubectl --context=docker-desktop -n monitoring port-forward svc/grafana 3000:3000
```

В консоли появится `Forwarding from 127.0.0.1:3000 -> 3000`. Открой [Silo Lab](http://localhost:3000/d/silo-lab) в браузере. Логин `labadmin`, пароль `grafana-lab-2026`. Если порт занят, замени `3000:3000` на `3001:3000` и открой `http://localhost:3001/d/silo-lab`.

| Раздел | Что смотреть |
|---|---|
| **Узлы** | Доступность Node Exporter, `Ready` по Kubernetes, CPU, память, сеть, чтение и запись дисков. |
| **Реплики Silo** | Готовность каждого Pod и число готовых реплик: `4 → 3 → 4`. |
| **Проверка S3** | Успех чтения и записи, сверка контрольной суммы, длительность и возраст последней проверки. |

Выбери **Last 15 minutes** и обновление **5s**. Если линии наложились, щёлкни по имени узла в легенде. CPU, память и диски могут отражать одну общую Linux-VM Docker Desktop.

Когда в Grafana видны четыре готовые реплики и две успешные S3-проверки, оставь дашборд открытым и вернись к [остановке узла в практике 1](01-silo-kubernetes-win.md#4-останови-один-рабочий-узел).

Сразу после `docker stop` на Windows-стенде S3-проба кратковременно показывала `0`: пока Kubernetes обновляет список доступных адресов сервиса (`EndpointSlice`), запрос может попасть на остановленный Pod и завершиться таймаутом или ошибкой `no route to host`. Таймаут пробы — до 12 секунд на отдельную S3-команду. После переключения проверь, что чтение и запись снова показывают `1`, результаты свежие, а узел всё ещё остановлен. Если ошибка сохраняется, перейди к диагностике ниже.

**Node Exporter Full (по желанию):** в Grafana открой **Dashboards → New → Import**, введи `1860`, нажми **Load**, выбери источник **Prometheus** и нажми **Import**. Если загрузка по ID не проходит, скачай [JSON со страницы дашборда](https://grafana.com/grafana/dashboards/1860-node-exporter-full/) и загрузи его через **Upload dashboard JSON file**. Выбирай `job = node` и нужный `instance`. Часть панелей, например `systemd`, у узлов `kind` может быть пустой.

## 3. Если Grafana показывает No data

Открой другое окно PowerShell:

```powershell
kubectl --context=docker-desktop -n monitoring port-forward svc/prometheus 9090:9090
```

Открой [Prometheus Targets](http://localhost:9090/targets). До отказа должны быть `UP` четыре цели `node` и по одной `kube-state-metrics` и `s3-probe`. Если проба доступна, но читает с ошибкой, проверь `before.txt`, затем посмотри лог:

```powershell
kubectl --context=docker-desktop -n silo-lab logs deployment/s3-probe -c probe --tail=30
```

Мониторинг удалишь вместе со стендом в [конце практики 3](03-warp-win.md#7-удали-учебный-стенд).
