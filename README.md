# container-log-collector

ホスト上の全 Docker コンテナのログを Kibana から閲覧するための Elastic Stack 9.6.0 構成。

```
Docker コンテナログ → Filebeat → Logstash → Elasticsearch → Kibana
(/var/lib/docker/containers/*/*.log)
```

| サービス | イメージ | 公開 |
| --- | --- | --- |
| elasticsearch | `docker.elastic.co/elasticsearch/elasticsearch:9.6.0` | `127.0.0.1:9200` |
| logstash | `docker.elastic.co/logstash/logstash:9.6.0` | なし（内部 5044/9600） |
| kibana | `docker.elastic.co/kibana/kibana:9.6.0` | `127.0.0.1:5601` |
| filebeat | `docker.elastic.co/beats/filebeat:9.6.0` | なし |

## 前提・注意

- **ローカル専用・認証なし**（`xpack.security.enabled=false`）。ポートは `127.0.0.1` のみに公開。外部公開・ポートの `0.0.0.0` 化はしないこと。
- Filebeat は root で動作し、`/var/lib/docker/containers`（ro）と `/var/run/docker.sock`（`:ro`）をマウントする。
- **`docker.sock` の `:ro` は安全策にならない**: `:ro` はソケットファイルの書き換えを防ぐだけで、Unix ソケット経由の Docker API 呼び出し（コンテナの作成・削除、ホストのマウントなど）は制限されない。このコンテナに侵入されると、実質的にホストの Docker 操作権限（≒ホストの root 相当）を取られうる。個人のローカル環境以外（不特定多数が触れる環境や本番）では、`docker-socket-proxy` 等で参照系 API のみに制限するか、`add_docker_metadata` を外して `docker.sock` をマウントしない構成を検討すること。
- Kibana のログには、Security Solution / Fleet 関連の `WARN` / `ERROR` が出ることがある（Kibana 9.6.0 で確認）。ログ閲覧（Discover）用途では使わない機能のもので、Kibana は healthy のまま動作している。
  - 起動直後（約20秒以内）に1回: `[ERROR][plugins.ruleRegistry] ILM policy .adhoc.alerts-security.attack.discovery.alerts-policy not found, using default .alerts-ilm-policy policy instead`（メッセージどおり、既定の ILM ポリシーにフォールバックする）。
  - 定期的（約1分ごと）: `[WARN][plugins.fleet] Error while trying to load prerelease flag from settings, defaulting to false`。
  - テレメトリ送信タイミング（起動約5分後）: `[ERROR][plugins.securitySolution] Error fetching value lists overview metrics: Cannot read properties of undefined (reading 'by_type')` 等。
  - 起動時: `xpack.encryptedSavedObjects.encryptionKey` 未設定の警告（アラート／アクション系 API が無効になる）。暗号化キーを設定しない限り出続けるが、ログ閲覧には不要。
- 単一ノード構成（レプリカなし。インデックスの health は yellow が通常）。
- メモリ上限: ES 2g / Logstash 1536m / Kibana 1g / Filebeat 512m（合計約 5 GiB）。
- `bootstrap.memory_lock=true` のため、ES 起動時に memlock ulimit が必要（compose で指定済み）。

## 起動・停止

```sh
docker compose up -d        # 起動（初回はイメージ取得と起動に数分）
docker compose ps           # 状態確認（healthy になるまで待つ）
docker compose logs -f filebeat logstash
docker compose stop         # 停止（データは保持）
docker compose down         # コンテナ削除（データは保持）
docker compose down -v      # コンテナ + ログデータ(volume)も削除
```

## Kibana でのログ閲覧

1. <http://localhost:5601> を開く（Data View `docker-logs` は初期構築時に API で作成済みの場合あり。無ければ以下で作成）。
2. **Stack Management → Data Views → Create data view**
   - Name: `docker-logs`
   - Index pattern: `docker-logs-*`
   - Timestamp field: `@timestamp`
3. **Discover** で Data View `docker-logs` を選び、時間範囲を調整して閲覧する。

### コンテナ名などでの検索（KQL 例）

| フィールド | 例 |
| --- | --- |
| `container.name` | `container.name : "my-app"` |
| `container.image.name` | `container.image.name : nginx*` |
| `container.id` | `container.id : abc123*` |
| `log.file.path` | ログファイルパス |
| `message` | `message : "error"` |
| `stream` | `stdout` / `stderr` |

- `container.name` などの文字列フィールドは動的マッピングにより `text` + `.keyword` になる。集計・ソート・完全一致は `container.name.keyword` を使う（例: `container.name.keyword : "my-app"`）。
- 短命なコンテナのログは Filebeat の検出間隔（既定 10 秒）の都合で、反映が十数秒遅れることがある。

## ディスク容量管理

- ログは日次インデックス `docker-logs-YYYY.MM.dd` に保存され、**自動削除されない**。放置するとディスクを消費し続ける。
- ES はディスク使用率が高い（既定 85% / 90% / 95%）とシャード割当停止・読み取り専用化を行う。
- 定期的に古いインデックスを削除する（例）:

  ```sh
  curl -s 'http://127.0.0.1:9200/_cat/indices/docker-logs-*?v&h=index,store.size'
  curl -X DELETE 'http://127.0.0.1:9200/docker-logs-2026.01.01'
  ```
- Kibana の Index Lifecycle Management / Index Management から保持期間ポリシーを設定することも可能。
- 使用量は `docker system df -v`（`container-log-collector_elasticsearch-data`）でも確認できる。
