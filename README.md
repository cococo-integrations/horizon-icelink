# Horizon iCE LiNK for CoCoCo

A [CoCoCo](https://wearecococo.com) module that connects Horizon finishing
machines through Horizon's iCE LiNK cloud:

- **machine status**, recorded on CoCoCo work centres;
- **production**, when asked for: each machine's counters, speed and error number over time, and
  one production report per run;
- **live readings** on request: speed, counters, current job and today's count;
- **starting and stopping barcode jobs**, only where an installation permits it.

**Nothing happens by default.** The schedule, recording production and machine
control are all off until you turn them on. Reading never changes anything in iCE LiNK.

The module owns the integration and its release, a network and an HTTP device for
the iCE LiNK API, the service account with its IAM policy, and the installed
instance. It does not create work centres.

> **Status: 0.3.0.** Login, reading and recording status were tried against a live
> iCE LiNK account. Starting and stopping a job have only been tested offline.

## Quick start

You need an iCE LiNK account with an Automation or Enterprise license.

```hcl
module "icelink" {
  source = "github:cococo-integrations/horizon-icelink"
  ref    = "v0.3.0"
  inputs = {
    icelink_url        = "https://eu-rest-api.horizon-icelink.com/api/v1"
    account_id         = var.icelink_account_id
    username           = var.icelink_username
    bot_email          = var.integration_bot_email
    utc_offset_minutes = 60
    daylight_saving    = "eu"
  }
}

work_center "folder" {
  name         = "Folder"
  externalId   = "icelink:<device ID>"
  resourceType = "MACHINE"
}
```

1. `cococo modules install .`, then check, plan and apply.
2. **Set the `password` secret** on the integration instance. It is write-only:
   never put it in configuration or a variables file.
3. Start the instance: a new one is paused. Then run `list_devices`. It shows every machine and the external ID its work centre
   needs.
4. Run `sync_now` and look at the work centres.
5. Turn on `schedule_sync`, and `record_production` if you want counts and runs.

## Inputs

| Input | Required | Default | Description |
| --- | --- | --- | --- |
| `icelink_url` | yes | | API base URL for your region, including `/api/v1`: `ap-`, `us-` or `eu-rest-api.horizon-icelink.com` |
| `account_id` | yes | | iCE LiNK activation ID |
| `username` | yes | | iCE LiNK user ID. Keep it fixed: it decides the language of responses |
| `bot_email` | yes | | Email of the service account the integration runs as |
| `utc_offset_minutes` | yes | | The site's standard-time offset from UTC, in minutes |
| `daylight_saving` | | `none` | `eu` adds an hour from the last Sunday of March to the last Sunday of October |
| `device_ids` | | empty | Comma-separated devices to read. Empty reads every device |
| `schedule_sync` | | `false` | Record status every minute |
| `record_production` | | `false` | With `schedule_sync`, also record counts, progress and runs |
| `allow_control` | | `false` | Permit `start_job` and `stop_job` |
| `operator_id` | | empty | iCE LiNK login ID sent when stopping a job, which iCE LiNK requires |
| `instance_name`, `network_name` | | `Horizon iCE LiNK` | Names in CoCoCo |
| `device_identifier` | | `horizon-icelink-api` | Changing it replaces the device |

**Outputs:** `integration_id`, `definition_id`, `device_id`, `network_id`,
`instance_id`, `service_account_id`.

## Actions

Running any Action needs the `integrationInstance:write` permission.

| Action | Acts on a machine? | What it does |
| --- | --- | --- |
| `list_devices` | no | Machines, their work centres, and devices skipped for having no ID |
| `device_status` | no | Live status, speed, counters, current job, today's count and the job started through CoCoCo |
| `sync_now` | no | Records every machine's status in CoCoCo once |
| `control_status` | no | Whether control is on and an operator is set |
| `start_job` | **yes** | Starts a barcode job. A job ID iCE LiNK does not know is registered as a new job |
| `stop_job` | **yes** | Stops or pauses it: iCE LiNK has one call for both |

An empty list in a result arrives as `{}`, not `[]`, although the integration marks
its lists (seen on the platform in December 2026). Treat both as empty.

## Starting and stopping machines

With `allow_control` off, `start_job` and `stop_job` return `refused` and send
nothing. The check is inside the integration, so an app cannot go around it. Turn
it on only where people at the machines expect it. It protects against accidents,
not against someone who may edit the instance.

| Outcome | Meaning |
| --- | --- |
| `started`, `stopped` | iCE LiNK confirmed it |
| `refused` | Control is off, or no operator is configured. Nothing was sent |
| `failed` | It was certainly not carried out |
| `unknown` | It may or may not have been. **Check the machine before trying again** |

Commands are never repeated automatically. `unknown` covers timeouts, machines
that did not answer, and stop errors, because iCE LiNK can report an error for a
stop that worked.

## Status

| iCE LiNK | Work centre status |
| --- | --- |
| Running | `RUNNING` |
| ChangingOver | `SETUP` |
| Idling | `IDLE` |
| Stopped | `STOPPED` |
| Error | `ERROR` |
| Down (shown as "Power off" in iCE LiNK) | `CUSTOM`, "Power off": CoCoCo counts `DOWN` as a breakdown |
| anything else | `CUSTOM`, with iCE LiNK's text |

iCE LiNK does not say when a machine last reported, so a status is dated when it
was read.

**Today's count** is the rise of life counter 0 since the day's first sync. It is
marked `partial` when that sync came more than five minutes after midnight or the
counter was reset. There is none until a sync has run that day.

## Production

With `record_production` and `schedule_sync` on, every minute records:

| Record | Content | When |
| --- | --- | --- |
| Metric `icelink_<device ID>_total` | Life counter 0 | The machine is not off |
| Metric `icelink_<device ID>_counter_<number>` | Each other life counter, once it has counted | The machine is not off |
| Metric `icelink_<device ID>_error` | The error number, and 0 when there is none | From the machine's first error on |
| Metric `icelink_<device ID>_speed` | iCE LiNK's speed, for which it names no unit | The speed is above 0 |
| Progress point | Count so far, pace per minute, phase | During a run |
| Production report | Start, end and count, on the machine's work centre | Once, when a run ends |

The error number is a `STATUS` metric, so `metricStateDuration` gives the time lost to
each number. iCE LiNK sends it as `error_no`, which is not in its specification, and
so far it has only been seen empty. A number that is not numeric goes to the log. At
most 20 new metrics besides totals are set up in a minute; the rest follow in the next.

A **run** is the time a machine says Running or its counter rises. It ends after two
quiet readings. Times are accurate to about a minute, and two short runs can merge.
A run is marked `partial` in the report's metadata when its start or end was missed:
the counter was reset, readings were missing for over five minutes, or recording
began while it ran.

The count is the machine's own total. iCE LiNK's live status has no waste, so the
report leaves waste unknown. A report that CoCoCo refuses is kept and sent again.

**No job is ever created.** If the machine gives a job ID and one CoCoCo job has that
number, the report is linked to it. Otherwise the report carries the ID as the
grouping key `icelink_job_id` and is left not final, so that it can be linked later.

## Where iCE LiNK differs from its specification

The client follows Horizon's *iCE LiNK Web API Specification* 1.0.0-R27, and each
call in `lua/libraries/icelink.lua` and `http.lua` names its section. Seen live in
December 2026:

- Device calls report failure in `error`, not `error_no`. Both are read.
- A refused login is HTTP 400 with `invalid_grant`.
- There is no device list. The speeds endpoint returns every device, so that is
  used. Its speeds stayed at 0 for a machine that had run, so they are ignored.
- A device can have an empty ID. It cannot be addressed and is skipped.
- Too many requests get HTTP 429. The specification gives no limit. A sync stops
  there and keeps what it has read.

## CLI plugin

`cococo horizon-icelink` with `instances`, `status`, `devices`,
`live [DEVICE_ID ...]`, `sync`, `control` or `run ACTION [JSON]`. Starting and
stopping have no shortcut on purpose.

## Development

```sh
cococo test --environment prod .            # offline Lua tests
python3 scripts/check-plugin.py             # CLI plugin tests
cococo check --environment prod --offline . # configuration checks
```

Offline checks skip the type check of the Lua. Run `cococo check` from a stack
that uses the module, against a platform, to include it.

Published releases are immutable. To change the integration, copy the newest
`releases/v…` directory, raise `version` in its `main.cococo`, then append the
label and add the module and definition in the root `main.cococo`.
