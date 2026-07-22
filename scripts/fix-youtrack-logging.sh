#!/usr/bin/env bash
# fix-youtrack-logging.sh
#
# Recreates the YouTrack container with awslogs flags and installs CloudWatch
# Agent on the running instance. Run once after `cdk deploy YouTrackStack`.
#
# Usage: ./scripts/fix-youtrack-logging.sh

set -euo pipefail

# Python builds the SSM payload — no bash JSON-escaping nightmares
python3 << 'PYEOF'
import json
import subprocess
import sys

INSTANCE_ID = "i-07f47d6f9108e5bb6"
REGION = "eu-west-1"

# CW Agent config — Python dict, no escaping needed
cw_config = json.dumps({
    "logs": {
        "logs_collected": {
            "files": {
                "collect_list": [
                    {
                        "file_path": "/var/log/cloud-init-output.log",
                        "log_group_name": "/aws/ec2/youtrack/cloud-init",
                        "log_stream_name": "{instance_id}",
                        "timezone": "UTC"
                    },
                    {
                        "file_path": "/var/log/messages",
                        "log_group_name": "/aws/ec2/youtrack/system",
                        "log_stream_name": "{instance_id}",
                        "timezone": "UTC"
                    }
                ]
            }
        }
    }
})

commands = [
    "set -euxo pipefail",

    # --- Recreate container with awslogs ---
    "echo '>>> Stopping old container'",
    "docker stop youtrack",
    "docker rm youtrack",

    "echo '>>> Re-authenticating to ECR'",
    "aws ecr get-login-password --region eu-west-1 "
    "| docker login --username AWS --password-stdin "
    "640664844884.dkr.ecr.eu-west-1.amazonaws.com",

    "echo '>>> Starting container with awslogs driver'",
    (
        "docker run -d --name youtrack --restart=always"
        " --log-driver=awslogs"
        " --log-opt awslogs-region=eu-west-1"
        " --log-opt awslogs-group=/aws/ec2/youtrack/container"
        " --log-opt awslogs-stream=youtrack"
        " -p 8080:8080"
        " -v /var/youtrack-data/data:/opt/youtrack/data"
        " -v /var/youtrack-data/conf:/opt/youtrack/conf"
        " -v /var/youtrack-data/logs:/opt/youtrack/logs"
        " -v /var/youtrack-data/backups:/opt/youtrack/backups"
        " 640664844884.dkr.ecr.eu-west-1.amazonaws.com/youtrack:latest"
    ),
    "docker ps | grep youtrack",

    # --- Install and configure CloudWatch Agent ---
    "echo '>>> Installing CloudWatch Agent'",
    "yum install -y amazon-cloudwatch-agent",

    "echo '>>> Writing CW Agent config'",
    # Single-quoted echo is safe: the JSON contains no single quotes
    f"echo '{cw_config}' > /opt/aws/amazon-cloudwatch-agent/etc/amazon-cloudwatch-agent.json",

    "echo '>>> Enabling and starting CW Agent'",
    "systemctl enable amazon-cloudwatch-agent",
    "systemctl start amazon-cloudwatch-agent",
    "systemctl is-active amazon-cloudwatch-agent",

    "echo '>>> All done'",
]

params = json.dumps({"commands": commands})

print(f"==> Sending SSM command to {INSTANCE_ID}...")
result = subprocess.run(
    [
        "aws", "ssm", "send-command",
        "--region", REGION,
        "--instance-ids", INSTANCE_ID,
        "--document-name", "AWS-RunShellScript",
        "--comment", "Restore YouTrack awslogs + install CW Agent",
        "--parameters", params,
        "--output", "text",
        "--query", "Command.CommandId",
    ],
    capture_output=True, text=True, check=True
)
command_id = result.stdout.strip()
print(f"==> Command ID: {command_id}")

print("==> Waiting for completion (may take 2-3 min)...")
subprocess.run(
    [
        "aws", "ssm", "wait", "command-executed",
        "--region", REGION,
        "--command-id", command_id,
        "--instance-id", INSTANCE_ID,
    ],
    check=True
)

print("==> Fetching output...")
invocation = subprocess.run(
    [
        "aws", "ssm", "get-command-invocation",
        "--region", REGION,
        "--command-id", command_id,
        "--instance-id", INSTANCE_ID,
        "--output", "json",
    ],
    capture_output=True, text=True, check=True
)
data = json.loads(invocation.stdout)

print(f"\nStatus: {data['Status']}")
print("\n--- stdout ---")
print(data.get("StandardOutputContent", ""))
if data.get("StandardErrorContent", "").strip():
    print("--- stderr ---")
    print(data["StandardErrorContent"])

if data["Status"] != "Success":
    print(f"\nERROR: Command did not succeed (status={data['Status']})", file=sys.stderr)
    sys.exit(1)

print("\n==> Success. YouTrack container and CW Agent are running.")
PYEOF
