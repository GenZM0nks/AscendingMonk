# How to add logs to monitoring
First, SSH into the VM and locate the Alloy configuration (currently at `/etc/alloy/config.alloy`).
Then back up the old configuration.
Open an editor on the file.
Then add a new `local.file_match` for the new file as follows:

```hcl
local.file_match "<name>" {
  path_targets = [
    {
      __path__ = "/var/log/<x>/<log-title>.log",
      job      = "<job-name>",
      host     = "prod-azure-vm",
    },
  ]
}
```

Then add a `loki.source.file` to forward the log to Loki, which forwards it to Grafana Cloud:

```hcl
loki.source.file "<name>" {
  targets    = local.file_match.<name>.targets
  forward_to = [loki.process.<name>.receiver]
}
```

and define a receiver which pulls log entries based on timestamps to eliminate duplicates when Loki forwards entries to Grafana:

```hcl
loki.process "<name>" {
  forward_to = [loki.write.cloud.receiver]

  stage.json {
    expressions = {
      timestamp = "",
    }
  }

  stage.timestamp {
    source            = "timestamp"
    format            = "RFC3339"
    action_on_failure = "skip"
  }
}
```

Note that the three `"<name>"`s above must match, and indicate a placeholder. Don't include the brackets!

You may also want to run `sudo alloy fmt /etc/alloy/config.alloy` after updating the configuration and copy and paste the output back into the configuration for nice alignment like with Terraform.

Then run `sudo alloy validate /etc/alloy/config.alloy` and handle any errors.

Allow the user `alloy` to read the log with `sudo setfacl -m u:alloy:r /var/log/<x>/<log-file>`.
You may also need to grant the user traversal on the parent folder with `sudo setfacl -m u:alloy--x /var/log/<x>`

Then reload the Alloy configuration with `sudo systemctl reload alloy`.
Finally, query the logs on Grafana Cloud by navigating to "Explore" on our stack page [link](https://prudentzeppelin598.grafana.net/explore?schemaVersion=1&panes=%7B%22uie%22%3A%7B%22datasource%22%3A%22grafanacloud-logs%22%2C%22queries%22%3A%5B%7B%22refId%22%3A%22A%22%2C%22expr%22%3A%22%22%2C%22queryType%22%3A%22range%22%2C%22datasource%22%3A%7B%22type%22%3A%22loki%22%2C%22uid%22%3A%22grafanacloud-logs%22%7D%2C%22editorMode%22%3A%22builder%22%2C%22direction%22%3A%22backward%22%7D%5D%2C%22range%22%3A%7B%22from%22%3A%22now-1h%22%2C%22to%22%3A%22now%22%7D%2C%22compact%22%3Afalse%7D%7D), then click "code" next to the highlighted "build" all the way to the right, and type `{job="<job-name>"}`. You should start seeing queries. If not, go to debugging below (the last section of this document).

## Debugging failed queries or a failed restart

1. SSH into our VM.
2. Run `sudo journalctl -u alloy -n <how-many-lines-you-want> --no-pager` and inspect the results.

If logs were rotated and you get "no permission", run the `setfacl` line on the log file from above again.
