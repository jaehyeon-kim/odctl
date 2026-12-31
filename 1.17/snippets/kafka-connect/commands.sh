# Commands from docs/guides/kafka-connect.md. .github/scripts/smoke.sh runs each
# section, the register section from this folder, where demo-datagen.json is.

# smoke.sh does not run the up sections, because the e2e workflow starts
# each profile itself; they are the commands as the page shows them.
# --8<-- [start:up]
odctl up kafka-lite
# --8<-- [end:up]

# --8<-- [start:up-postgres]
odctl up postgres kafka-lite
# --8<-- [end:up-postgres]

# --8<-- [start:plugins]
curl -s http://127.0.0.1:8083/connector-plugins
# --8<-- [end:plugins]

# --8<-- [start:register]
curl -X POST -H 'Content-Type: application/json' \
  http://127.0.0.1:8083/connectors -d @demo-datagen.json
# --8<-- [end:register]

# --8<-- [start:read]
docker exec kafka /opt/kafka/bin/kafka-console-consumer.sh --bootstrap-server broker-1:19092 \
  --topic customers --from-beginning --max-messages 3 --timeout-ms 60000 \
  --formatter-property print.key=true
# --8<-- [end:read]

# --8<-- [start:status-remove]
curl -s http://127.0.0.1:8083/connectors/demo-datagen/status
curl -X DELETE http://127.0.0.1:8083/connectors/demo-datagen
# --8<-- [end:status-remove]

# --8<-- [start:logs]
docker logs --tail 40 connect
# --8<-- [end:logs]

# --8<-- [start:cdc-table]
docker exec postgres psql -U user -d odctl -c "
  CREATE TABLE cdc.stock (item TEXT PRIMARY KEY, quantity INT);" -c "
  INSERT INTO cdc.stock VALUES ('tea', 10);"
# --8<-- [end:cdc-table]

# --8<-- [start:cdc-register]
curl -X POST -H 'Content-Type: application/json' \
  --data @demo-cdc.json http://127.0.0.1:8083/connectors
# --8<-- [end:cdc-register]

# --8<-- [start:cdc-first]
docker exec kafka /opt/kafka/bin/kafka-console-consumer.sh --bootstrap-server broker-1:19092 \
  --topic shop.cdc.stock --from-beginning --max-messages 1 --timeout-ms 60000
# --8<-- [end:cdc-first]

# --8<-- [start:cdc-change]
docker exec postgres psql -U user -d odctl -c "
  UPDATE cdc.stock SET quantity = 9 WHERE item = 'tea';"

docker exec kafka /opt/kafka/bin/kafka-console-consumer.sh --bootstrap-server broker-1:19092 \
  --topic shop.cdc.stock --from-beginning --max-messages 2 --timeout-ms 60000
# --8<-- [end:cdc-change]

# --8<-- [start:cdc-remove]
# Connect keeps how far a connector has read. Only a stopped one can forget it.
curl -X PUT http://127.0.0.1:8083/connectors/demo-cdc/stop
until curl -s http://127.0.0.1:8083/connectors/demo-cdc/status | grep -q '"tasks":\[\]'; do sleep 1; done
curl -X DELETE http://127.0.0.1:8083/connectors/demo-cdc/offsets
curl -X DELETE http://127.0.0.1:8083/connectors/demo-cdc

# The slot makes PostgreSQL keep its log for the connector, so drop it as well.
docker exec postgres psql "dbname=odctl user=user replication=database" \
  -c "DROP_REPLICATION_SLOT demo_cdc WAIT"
docker exec postgres psql -U user -d odctl -c "DROP TABLE cdc.stock;"
docker exec kafka /opt/kafka/bin/kafka-topics.sh --bootstrap-server broker-1:19092 \
  --delete --topic shop.cdc.stock
# --8<-- [end:cdc-remove]
