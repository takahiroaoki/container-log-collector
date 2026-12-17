# container-log-collector

Elastic Stack 9.6.0 setup for browsing the logs of all Docker containers on the host in Kibana.

```
Docker container logs -> Filebeat -> Logstash -> Elasticsearch -> Kibana
(/var/lib/docker/containers/*/*.log)
```

| Service       | Exposed                   | Notes                                                                                               |
| ------------- | ------------------------- | --------------------------------------------------------------------------------------------------- |
| elasticsearch | `127.0.0.1:9200`          | single node; config in `elasticsearch/config/elasticsearch.yml`                                     |
| setup         | none                      | one-shot: sets the `kibana_system` password, registers the ILM policy and index template (`setup/`) |
| logstash      | none (internal 5044/9600) | pipeline in `logstash/pipeline/logstash.conf`                                                       |
| kibana        | `127.0.0.1:5601`          | config in `kibana/config/kibana.yml`                                                                |
| filebeat      | none                      | reads container log files and the Docker socket                                                     |

## Quick start

```sh
cp .env.example .env        # then set every value in .env (see comments in the file)
docker compose up -d        # first start takes a few minutes (image pull)
docker compose ps -a        # wait until healthy; `setup` should be Exited (0)
```

`.env` is required: `docker compose` fails immediately if `ELASTIC_PASSWORD`, `KIBANA_PASSWORD` or `KIBANA_ENCRYPTION_KEY` is unset or empty (this also applies to `docker compose down`/`stop`). Generate values with `openssl rand -hex 32`. `.env` is git-ignored.

Log in to Kibana at <http://localhost:5601> as `elastic` with the `ELASTIC_PASSWORD` from `.env`.

```sh
docker compose logs -f filebeat logstash
docker compose stop         # stop (data kept)
docker compose down         # remove containers (data kept)
docker compose down -v      # remove containers and the log data volume
```

## Notes and limitations

- **Local use only**: authentication is enabled but there is no TLS, and ports are bound to `127.0.0.1`. Do not expose them externally.
- `ELASTIC_PASSWORD` only takes effect when the Elasticsearch volume is first created. To change it later, use the Elasticsearch security API or recreate the volume (`down -v`, which deletes all log data).
- `setup` JSON-escapes `KIBANA_PASSWORD`, so it may contain `"` or `\`.
- Logstash writes as `elastic`. For anything beyond local use, switch to a dedicated write-only user and consider setting `XPACK_SECURITY_ENCRYPTIONKEY` / `XPACK_REPORTING_ENCRYPTIONKEY` (not done here).
- Filebeat runs as root and mounts `/var/run/docker.sock`. `:ro` does not restrict Docker API calls over the socket, so a compromised Filebeat is effectively root on the host. Outside a personal machine, use a read-only `docker-socket-proxy`, or remove `add_docker_metadata` and the socket mount.
- Kibana may log harmless `WARN`/`ERROR` lines from Security Solution/Fleet features (unused here) while staying healthy.
- Memory limits: Elasticsearch 2g, Logstash 1536m, Kibana 1g, Filebeat 512m (about 5 GiB in total).

## Retention

- Logs go to one index per day, `docker-logs-YYYY.MM.dd`. The date in the index name is UTC.
- ILM policy `docker-logs` deletes an index 2 days after its creation (no rollover is used, so `min_age` counts from index creation). Since an index is created when the first log of the UTC day arrives, a log line is kept for roughly 1 to 2 days.
- The `setup` service registers the policy (`setup/ilm-policy.json`) and the index template (`setup/index-template.json`, which attaches the policy and sets replicas to 0 so a single node is green) on `docker compose up`. It also applies both settings to existing `docker-logs-*` indices.
- To change the retention, edit `min_age` in `setup/ilm-policy.json` and run `docker compose run --rm setup` (or `docker compose up -d`). ILM checks every 10 minutes by default.
- Existing indices older than the retention are deleted shortly after the policy is first applied.
- Manual deletion, if needed:

  ```sh
  curl -u elastic:"$ELASTIC_PASSWORD" 'http://127.0.0.1:9200/_cat/indices/docker-logs-*?v&h=index,health,store.size'
  curl -X DELETE -u elastic:"$ELASTIC_PASSWORD" 'http://127.0.0.1:9200/docker-logs-2026.01.01'
  ```

## Browsing logs in Kibana

1. Open **Stack Management -> Data Views -> Create data view**: name `docker-logs`, index pattern `docker-logs-*`, timestamp field `@timestamp`.
2. Open **Discover**, select the `docker-logs` data view and adjust the time range.

Useful fields:

| Field                  | Example (KQL)                   |
| ---------------------- | ------------------------------- |
| `container.name`       | `container.name : "my-app"`     |
| `container.image.name` | `container.image.name : nginx*` |
| `container.id`         | `container.id : abc123*`        |
| `log.file.path`        | log file path                   |
| `message`              | `message : "error"`             |
| `stream`               | `stdout` / `stderr`             |

- String fields are mapped dynamically as `text` plus `.keyword`. Use `container.name.keyword` for aggregation, sorting and exact match.
- Logs of short-lived containers can appear with a delay of ten-odd seconds (Filebeat scans for new files every 10 seconds by default).
