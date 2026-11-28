# Практика 3 · Windows: нагрузочный тест Warp на четырёх и трёх узлах

Запусти два одинаковых теста Warp в Docker. Сначала все четыре Pod Silo работают, затем один рабочий узел выключен, а три оставшихся обслуживают запросы. Переход между режимами виден в Grafana; Warp сравнивает уже установившиеся режимы.

## 1. Проверь стенд и Grafana

К этому шагу тебе нужен стенд из [практики 1](01-silo-kubernetes-win.md) с [мониторингом из практики 2](02-monitoring-win.md). Выполняй команды из папки `lab-silo-warp` в PowerShell, **не внутри `s3-client`**:

```powershell
Get-Item .\warp-run.ps1, .\monitoring\kustomization.yaml
kubectl --context=docker-desktop get nodes
kubectl --context=docker-desktop -n silo-lab rollout status sts/silo --timeout=180s
kubectl --context=docker-desktop -n silo-lab get pods -l app=silo -o wide
```

Ожидай четыре узла `Ready`, четыре Pod `1/1` и четыре разных узла в колонке `NODE`. В **Docker Desktop → Settings → Kubernetes** проверь, что включена **Show system containers (advanced)**. Без неё [`warp-run.ps1`](warp-run.ps1) не сможет использовать сеть контейнера управляющего узла и остановится с сообщением `Cannot use network of ...`. Если настройка уже включена, при этой ошибке проверь, что управляющий узел запущен и Docker CLI смотрит на Docker Desktop.

Если Grafana ещё не открыта, в **отдельном окне PowerShell** запусти:

```powershell
kubectl --context=docker-desktop -n monitoring port-forward svc/grafana 3000:3000
```

Оставь окно работать. Открой [Silo Lab](http://localhost:3000/d/silo-lab), вход `labadmin` / `grafana-lab-2026`. Выбери **Last 15 minutes**, обновление **5s**. До запуска ожидай четыре готовые реплики и обе S3-проверки `1`.

## 2. Проверь образ и параметры Warp

```powershell
$WarpImage = 'minio/warp@sha256:72ae1b02216b51bd102b73a6923b597c092a5acc7a655c936c2f31bee897a7c5'
docker run --rm $WarpImage --version
```

Ожидай `warp version 1.3.1 - 143bf4f`. [`warp-run.ps1`](warp-run.ps1) получает IP всех готовых Pod и отправляет запросы по кругу напрямую на них через сеть контейнера `control-plane`. Для обоих прогонов: **45 с**, **8 параллельных операций суммарно**, **128 начальных объектов по 256 KiB**, профиль **70% GET / 20% PUT / 10% DELETE**. Warp очищает отдельный бакет `warp-silo-benchmark`; контрольный бакет `lab-files` ему не передаётся.

## 3. Прогон A: 4 узла

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\warp-run.ps1 4
Get-ChildItem .\warp-results\4-nodes
```

Параметр `ExecutionPolicy` действует только для этого процесса PowerShell. Ожидай четыре строки `Pod → узел → IP`, сводку `Cluster Total` и ненулевую скорость по всем четырём адресам. В `warp-results\4-nodes` должны быть `warp.log`, `mixed.csv.zst`, `targets.txt`, `start-utc.txt`, `end-utc.txt`. Сохрани скриншот Grafana.

## 4. Прогон B: 3 узла

В том же окне PowerShell найди и выбери рабочий узел с Pod Silo. Если имя отличается, замени значение `$Node`. **Не выбирай `control-plane`.**

```powershell
kubectl --context=docker-desktop -n silo-lab get pods -l app=silo -o wide
$Node = 'desktop-worker'
kubectl --context=docker-desktop get node $Node
docker stop $Node
kubectl --context=docker-desktop -n silo-lab get sts silo --watch
```

Когда увидишь `3/4`, нажми **Ctrl+C**. В Grafana дождись свежих успешных S3-проверок, затем выполни:

```powershell
docker inspect --format '{{.State.Status}}' $Node
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\warp-run.ps1 3
docker inspect --format '{{.State.Status}}' $Node
Get-ChildItem .\warp-results\3-nodes
```

До и после Warp ожидай `exited`, в сводке — три адреса с нагрузкой. Сделай второй скриншот, пока узел выключен. Верни его, даже если Warp завершился ошибкой:

```powershell
docker start $Node
kubectl --context=docker-desktop wait --for=condition=Ready "node/$Node" --timeout=180s
kubectl --context=docker-desktop -n silo-lab rollout status sts/silo --timeout=180s
kubectl --context=docker-desktop -n silo-lab get sts silo
```

Ожидай `4/4`. Чтобы повторить пару, сначала освободи `warp-results`, например `Rename-Item -LiteralPath .\warp-results -NewName warp-results-pair-1`.

## 5. Сравни цифры Warp

```powershell
foreach ($N in 4, 3) {
    Write-Host "`n$N nodes"
    Select-String -Path ".\warp-results\$N-nodes\warp.log" -Pattern 'Cluster Total|^Operation:|^Requests considered' -Context 0,1
}
```

Перенеси в таблицу `Cluster Total` в `obj/s` и `MiB/s`, GET p99 и PUT p99 (строка `99%` в задержке запроса, не `TTFB`), число адресов с нагрузкой и ошибки, показанные в отчёте. Проверь, что `end-utc.txt` есть для обоих запусков: он появляется только после успешного выхода Warp и сохранения файла измерений. [Контрольные цифры](03-warp.md#5-сравни-цифры-warp) — пример, их не надо воспроизводить на Windows.

При желании пересчитай отчёт из сырых файлов через тот же Docker-образ. Сравнивай `analyze` с `analyze`: окно агрегации может отличаться от первоначального отчёта.

```powershell
$Results = (Resolve-Path .\warp-results).Path
foreach ($N in 4, 3) {
    docker run --rm --mount "type=bind,src=$Results,dst=/results,readonly" $WarpImage analyze --no-color "/results/$N-nodes/mixed.csv.zst"
}
```

Ожидай отдельные отчёты `GET`, `PUT`, `DELETE` и `Total` для обоих прогонов. Для сдачи достаточно отчётов `warp analyze` выше. Если `zstd.exe` уже установлен, можно дополнительно подсчитать ошибки по полным данным. Если команды нет, пропусти следующий блок: отдельно устанавливать `zstd.exe` не нужно.

```powershell
foreach ($N in 4, 3) {
    $Rows = @(zstd.exe -dc ".\warp-results\$N-nodes\mixed.csv.zst" | ConvertFrom-Csv -Delimiter "`t" | Where-Object { $_.op -in 'GET', 'PUT', 'DELETE' })
    $Failed = @($Rows | Where-Object { $_.error }).Count
    "$N nodes: $Failed errors / $($Rows.Count) operations"
}
```

Посчитай изменение скорости: `(операций/с на 3 узлах ÷ операций/с на 4 узлах − 1) × 100%`. Один результат пары не показывает, какой режим всегда быстрее: узлы и Warp делят ресурсы машины. Для дополнительной проверки повтори пару в обратном порядке.

## 6. Сопоставь с Grafana

```powershell
foreach ($N in 4, 3) {
    Write-Host "`n$N nodes (UTC)"
    Get-Content ".\warp-results\$N-nodes\start-utc.txt", ".\warp-results\$N-nodes\end-utc.txt"
}
```

Ожидай две пары UTC-отметок. На дашборде выбери интервал от начала первого прогона до восстановления узла. **Узлы:** `up` и `Ready` падают для одного узла, RX/TX на живых узлах меняется под нагрузкой. **Реплики Silo:** задано 4, готово `4 → 3 → 4`. **Проверка S3:** важны свежие успешные результаты при трёх узлах. Сетевой график отражает весь трафик узла, а пропускную способность и p99 запросов бери из Warp.

Добавь в отчёт таблицу результатов, два скриншота Grafana и оба файла `targets.txt`. Коротко ответь: как изменились скорость и задержка? Осталась ли запись доступна и откуда ты это знаешь?

## 7. Удали учебный стенд

Сначала сохрани отчёт, верни остановленный узел, если он ещё выключен, и останови окна `port-forward` клавишами **Ctrl+C**. Из PowerShell в папке лабораторной:

```powershell
kubectl --context=docker-desktop delete -k .\monitoring --ignore-not-found=true --timeout=120s
kubectl --context=docker-desktop delete namespace silo-lab --ignore-not-found=true --timeout=120s
```

Ожидай `deleted`. Первая команда удаляет мониторинг и его кластерные роли. Вторая удаляет Silo, секрет, данные, бакеты и PVC. Контейнеры Warp уже удалены флагом `--rm`.

```powershell
kubectl --context=docker-desktop get namespace silo-lab monitoring --ignore-not-found --no-headers
kubectl --context=docker-desktop get clusterrole silo-lab-kube-state-metrics --ignore-not-found --no-headers
kubectl --context=docker-desktop get clusterrolebinding silo-lab-kube-state-metrics --ignore-not-found --no-headers
kubectl --context=docker-desktop get pv -o 'custom-columns=NAME:.metadata.name,NAMESPACE:.spec.claimRef.namespace' --no-headers | Select-String '\s+silo-lab$'
```

Ожидай пустой вывод; если PV ещё виден, подожди и повтори проверку. После сохранения отчёта удали собственные результаты, если они есть:

```powershell
if (Test-Path -LiteralPath .\warp-results) { Remove-Item -LiteralPath .\warp-results -Recurse -Force }
Test-Path -LiteralPath .\warp-results
```

Ожидай `False`. Переименованные копии собственных прогонов тоже можно удалить после сдачи; `warp-example/` входит в комплект. Если создавал Kubernetes только для лабы, останови его через **Docker Desktop → Kubernetes → Stop**. После остановки `docker ps -a --format '{{.Names}} {{.Image}}'` не должен показывать контейнеры четырёх узлов. Если кластер был общим, оставь его запущенным.
