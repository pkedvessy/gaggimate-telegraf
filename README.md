# GaggiMate Telegraf

Telegraf configuration for collecting GaggiMate Pro telemetry from MQTT and storing it in InfluxDB 3.

The configuration processes the raw telemetry published by the `gaggimate-bridge` and provides two measurements:

- `gaggimate` — raw/near-raw telemetry, one record per received status message
- `gaggimate_shots` — one aggregated record per completed espresso shot

## Architecture

```text
GaggiMate Pro
     │
     │ WebSocket
     ▼
gaggimate-bridge
     │
     │ raw MQTT
     ▼
   MQTT broker
     │
     ▼
   Telegraf
     │
     ├── json_v2
     │      │
     │      ▼
     │   gaggimate
     │
     └── Starlark shot aggregation
            │
            ▼
        gaggimate_shots
            │
            ▼
        InfluxDB 3
            │
            ▼
          Grafana
```

The bridge deliberately forwards the GaggiMate WebSocket messages without transforming the payload. Telemetry parsing and aggregation are handled by Telegraf.

## Repository layout

```text
gaggimate-telegraf/
├── gaggimate.conf
├── gaggimate_shot.star
└── README.md
```

The Starlark script is referenced by an absolute filesystem path:

```toml
[[processors.starlark]]
  namepass = ["gaggimate"]
  script = "/opt/telegraf-config/gaggimate_shot.star"
```

## Requirements

- Telegraf 1.39.x or compatible
- MQTT broker
- InfluxDB 3
- GaggiMate Pro with WebSocket telemetry
- `gaggimate-bridge` forwarding WebSocket messages to MQTT

## Environment configuration

Secrets and environment-specific connection details are not stored in Git.

The service loads:

```text
/etc/telegraf/telegraf.env
```

Example:

```dotenv
GAGGIMATE_MQTT_HOST=10.0.1.102
GAGGIMATE_MQTT_PORT=1883
GAGGIMATE_MQTT_USER=<MQTT_USER>
GAGGIMATE_MQTT_PASSWORD=<MQTT_PASSWORD>

INFLUXDB_HOST=10.0.1.104
INFLUXDB_PORT=8181
INFLUXDB_BUCKET=gaggimate
INFLUXDB_ORGANIZATION=<INFLUX_ORGANIZATION>
INFLUXDB_TOKEN=<INFLUX_TOKEN>
```

Do not commit this file.

Recommended permissions:

```bash
sudo chown root:telegraf /etc/telegraf/telegraf.env
sudo chmod 640 /etc/telegraf/telegraf.env
```

The systemd drop-in loads it with:

```ini
[Service]
EnvironmentFile=/etc/telegraf/telegraf.env
```

After changing the systemd configuration:

```bash
sudo systemctl daemon-reload
sudo systemctl restart telegraf
```

## MQTT

The bridge publishes raw GaggiMate WebSocket messages to:

```text
gaggimate/+/ws
```

Only status events are processed:

```text
tp = evt:status
```

The `tp` value is retained as a tag and is also used by the Telegraf `tagpass` filter.

## InfluxDB

The output uses the InfluxDB v2-compatible Telegraf output plugin:

```toml
[[outputs.influxdb_v2]]
  urls = ["http://$INFLUXDB_HOST:$INFLUXDB_PORT"]
  token = "$INFLUXDB_TOKEN"
  organization = "$INFLUXDB_ORGANIZATION"
  bucket = "$INFLUXDB_BUCKET"
```

The configured database/bucket is:

```text
gaggimate
```

## `gaggimate` measurement

The `gaggimate` measurement contains continuous telemetry.

Typical fields include:

```text
temperature
target_temperature
pressure
target_pressure
flow
process_active
process_elapsed
process_target
process_progress
process_state
process_label
scale_weight
scale_weight_current
scale_connected
water_level
tof_distance
grinder_target_duration
grinder_target_volume
grinder_volumetric_target
grinder_active
wifi_rssi
```

Profile information:

```text
profile
profile_uid
```

Original WebSocket event type:

```text
tp
```

## Shot aggregation

`gaggimate_shot.star` maintains in-memory state for the active shot.

A shot starts when:

```text
process_active: 0 → 1
```

During the shot it accumulates:

- sample count
- pressure sum
- maximum pressure
- flow sum
- maximum flow
- latest scale weight

The shot ends when:

```text
process_active: 1 → 0
```

A single `gaggimate_shots` record is then generated.

The original `gaggimate` metric is always preserved.

## `gaggimate_shots` measurement

One record is generated per completed shot.

Tags:

```text
profile
profile_uid
```

Fields:

```text
shot_id
duration_ms
target_weight
output_weight
avg_pressure
max_pressure
avg_flow
max_flow
```

The timestamp is the timestamp of the shot-ending telemetry message.

Example:

```sql
SELECT *
FROM gaggimate_shots
ORDER BY time DESC
LIMIT 10
```

## Grafana

Continuous telemetry uses the `gaggimate` measurement and the dashboard time range:

```sql
SELECT
    time,
    temperature,
    pressure,
    flow,
    scale_weight
FROM gaggimate
WHERE $__timeFilter(time)
ORDER BY time
```

The latest shot is independent of the dashboard time range:

```sql
SELECT *
FROM gaggimate_shots
ORDER BY time DESC
LIMIT 1
```

Shot history:

```sql
SELECT *
FROM gaggimate_shots
ORDER BY time DESC
```

## Installation

Clone the repository:

```bash
cd /opt
sudo git clone git@github.com:pkedvessy/gaggimate-telegraf.git telegraf-config
```

Update an existing deployment:

```bash
cd /opt/telegraf-config
git pull
```

Install the Telegraf configuration:

```bash
sudo cp /opt/telegraf-config/gaggimate.conf     /etc/telegraf/telegraf.d/gaggimate.conf
```

Verify that Telegraf can read the Starlark script:

```bash
sudo -u telegraf cat /opt/telegraf-config/gaggimate_shot.star
```

Validate the configuration:

```bash
sudo telegraf   --config /etc/telegraf/telegraf.conf   --config-directory /etc/telegraf/telegraf.d   --test
```

Note: MQTT inputs may report a connection/subscription error in test mode.

Restart:

```bash
sudo systemctl restart telegraf
```

Check status:

```bash
systemctl status telegraf
```

Follow logs:

```bash
journalctl -u telegraf -f
```

## Verifying telemetry

Latest telemetry:

```bash
influxdb3 query   --host http://localhost:8181   --token "$INFLUX_TOKEN"   --database gaggimate   "SELECT * FROM gaggimate ORDER BY time DESC LIMIT 10"
```

Latest shots:

```bash
influxdb3 query   --host http://localhost:8181   --token "$INFLUX_TOKEN"   --database gaggimate   "SELECT * FROM gaggimate_shots ORDER BY time DESC LIMIT 10"
```

## Design decisions

### Raw telemetry is preserved

The bridge does not interpret or transform the GaggiMate WebSocket payload.

The raw MQTT message remains the source for Telegraf processing.

### Telegraf owns transformation

JSON parsing, field mapping, filtering and shot aggregation are handled by Telegraf.

### Shot data is separate

High-frequency telemetry stays in:

```text
gaggimate
```

One-row-per-shot summaries are stored in:

```text
gaggimate_shots
```

This avoids duplicating the complete telemetry stream while providing a convenient dataset for shot history and dashboards.

### Shot aggregation is stateful

The Starlark processor maintains the current shot state in memory.

A Telegraf restart resets an in-progress shot. Completed shots already written to InfluxDB are unaffected.

### Credentials are never committed

MQTT passwords and InfluxDB tokens remain outside the repository.

## Recovery

The Git repository is the source of truth for the Telegraf configuration and shot aggregation logic.

Restore the repository:

```bash
cd /opt
git clone git@github.com:pkedvessy/gaggimate-telegraf.git telegraf-config
```

Restore:

```text
/etc/telegraf/telegraf.d/gaggimate.conf
/opt/telegraf-config/gaggimate_shot.star
```

Recreate the local environment file:

```text
/etc/telegraf/telegraf.env
```

Then:

```bash
sudo systemctl daemon-reload
sudo systemctl restart telegraf
```

Verify:

```bash
journalctl -u telegraf -f
```
