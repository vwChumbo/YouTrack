# YouTrack CloudWatch Logging Restoration — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Restore full CloudWatch observability for the YouTrack EC2 instance — 4 log groups, CloudWatch Agent, Docker awslogs driver, and EventBridge state change rule — into `main` branch `YouTrackStack`, then fix the running instance via SSM.

**Architecture:** All CDK changes go into `lib/youtrack-stack.ts`. The 4 log groups exist in AWS but are orphaned (removed from the CloudFormation stack today with DELETE_SKIPPED). They must be deleted first so CDK can recreate and own them. After `cdk deploy YouTrackStack`, a one-time SSM interactive session recreates the container with awslogs flags and installs CloudWatch Agent on the live instance.

**Tech Stack:** AWS CDK (TypeScript), `aws-cdk-lib` (LogGroup, CfnRule, CfnResourcePolicy), CloudWatch Agent (`amazon-cloudwatch-agent` yum package), Docker awslogs log driver, AWS SSM Run Command / Session Manager.

---

## File Map

| File | Action | What changes |
|---|---|---|
| `lib/youtrack-stack.ts` | Modify | Add 4 log groups, IAM additions, UserData additions (CW Agent + awslogs), EventBridge rule |
| `test/automation-stack.test.ts` | Modify | Fix stale assertions (cron 07→06, description, schedule count 2→3, add missing `instanceId` prop) |

No other files change. `lib/automation-stack.ts` and `bin/youtrack-app.ts` are untouched.

---

## Task 1: Fix stale AutomationStack tests

The automation-stack tests were written before today's schedule time and backup schedule changes. They currently fail due to stale cron expressions, wrong description text, wrong schedule count, and missing required `instanceId` prop.

**Files:**
- Modify: `test/automation-stack.test.ts`

- [ ] **Step 1: Run existing tests to see current failures**

```bash
cd C:\Users\A2I5GIV\Code\oneCloud && npm test -- --testPathPattern=automation-stack 2>&1
```

Expected: failures referencing `cron(0 7`, `7 AM UTC`, resource count `2`, and possibly missing `instanceId`.

- [ ] **Step 2: Replace the full test file**

```typescript
import * as cdk from 'aws-cdk-lib';
import { Template, Match } from 'aws-cdk-lib/assertions';
import { AutomationStack } from '../lib/automation-stack';

const TEST_INSTANCE_ID = 'i-test123456789abcdef0';
const TEST_ENV = { account: '640664844884', region: 'eu-west-1' };

function makeStack() {
  const app = new cdk.App();
  return new AutomationStack(app, 'TestAutomationStack', {
    instanceId: TEST_INSTANCE_ID,
    env: TEST_ENV,
  });
}

describe('AutomationStack', () => {
  test('creates primary start schedule at 06:00 UTC', () => {
    const template = Template.fromStack(makeStack());
    template.hasResourceProperties('AWS::Scheduler::Schedule', {
      Name: 'youtrack-start-schedule',
      Description: 'Start YouTrack EC2 instance Mon-Fri at 06:00 UTC (1-2h before work)',
      ScheduleExpression: 'cron(0 6 ? * MON-FRI *)',
      ScheduleExpressionTimezone: 'UTC',
      FlexibleTimeWindow: { Mode: 'OFF' },
    });
  });

  test('creates backup start schedule at 06:30 UTC', () => {
    const template = Template.fromStack(makeStack());
    template.hasResourceProperties('AWS::Scheduler::Schedule', {
      Name: 'youtrack-start-schedule-backup',
      Description: 'Backup start for YouTrack EC2 instance Mon-Fri at 06:30 UTC',
      ScheduleExpression: 'cron(30 6 ? * MON-FRI *)',
      ScheduleExpressionTimezone: 'UTC',
      FlexibleTimeWindow: { Mode: 'OFF' },
    });
  });

  test('creates stop schedule at 19:00 UTC', () => {
    const template = Template.fromStack(makeStack());
    template.hasResourceProperties('AWS::Scheduler::Schedule', {
      Name: 'youtrack-stop-schedule',
      Description: 'Stop YouTrack EC2 instance Mon-Fri at 7 PM UTC',
      ScheduleExpression: 'cron(0 19 ? * MON-FRI *)',
      ScheduleExpressionTimezone: 'UTC',
      FlexibleTimeWindow: { Mode: 'OFF' },
    });
  });

  test('creates exactly 3 schedules (primary start, backup start, stop)', () => {
    const template = Template.fromStack(makeStack());
    template.resourceCountIs('AWS::Scheduler::Schedule', 3);
  });

  test('creates 1 DLM lifecycle policy', () => {
    const template = Template.fromStack(makeStack());
    template.resourceCountIs('AWS::DLM::LifecyclePolicy', 1);
  });

  test('all schedules target the provided instance ID', () => {
    const template = Template.fromStack(makeStack());
    const schedules = template.findResources('AWS::Scheduler::Schedule');
    const scheduleList = Object.values(schedules);
    expect(scheduleList).toHaveLength(3);
    scheduleList.forEach((schedule: any) => {
      expect(schedule.Properties.Target.Input).toContain(TEST_INSTANCE_ID);
    });
  });

  test('start roles use ec2:StartInstances with Project=YouTrack tag condition', () => {
    const template = Template.fromStack(makeStack());
    template.hasResourceProperties('AWS::IAM::Policy', {
      PolicyDocument: Match.objectLike({
        Statement: Match.arrayWith([
          Match.objectLike({
            Action: 'ec2:StartInstances',
            Condition: { StringEquals: { 'ec2:ResourceTag/Project': 'YouTrack' } },
          }),
        ]),
      }),
    });
  });

  test('stop role uses ec2:StopInstances with Project=YouTrack tag condition', () => {
    const template = Template.fromStack(makeStack());
    template.hasResourceProperties('AWS::IAM::Policy', {
      PolicyDocument: Match.objectLike({
        Statement: Match.arrayWith([
          Match.objectLike({
            Action: 'ec2:StopInstances',
            Condition: { StringEquals: { 'ec2:ResourceTag/Project': 'YouTrack' } },
          }),
        ]),
      }),
    });
  });

  test('scheduler roles are assumed by scheduler.amazonaws.com', () => {
    const template = Template.fromStack(makeStack());
    template.hasResourceProperties('AWS::IAM::Role', {
      AssumeRolePolicyDocument: Match.objectLike({
        Statement: Match.arrayWith([
          Match.objectLike({ Principal: { Service: 'scheduler.amazonaws.com' } }),
        ]),
      }),
    });
  });

  test('DLM policy targets volumes tagged Backup=weekly-dlm', () => {
    const template = Template.fromStack(makeStack());
    template.hasResourceProperties('AWS::DLM::LifecyclePolicy', {
      Description: 'Weekly EBS snapshots for YouTrack data volume',
      State: 'ENABLED',
      PolicyDetails: Match.objectLike({
        ResourceTypes: ['VOLUME'],
        TargetTags: [{ Key: 'Backup', Value: 'weekly-dlm' }],
        Schedules: Match.arrayWith([
          Match.objectLike({
            Name: 'Weekly Friday Backup',
            RetainRule: { Count: 4 },
          }),
        ]),
      }),
    });
  });

  test('all schedules have retry policy with 3 attempts and 5 min event age', () => {
    const template = Template.fromStack(makeStack());
    template.hasResourceProperties('AWS::Scheduler::Schedule', {
      Target: Match.objectLike({
        RetryPolicy: { MaximumRetryAttempts: 3, MaximumEventAgeInSeconds: 300 },
      }),
    });
  });

  test('exports required stack outputs', () => {
    const template = Template.fromStack(makeStack());
    template.hasOutput('StartScheduleArn', {});
    template.hasOutput('StopScheduleArn', {});
    template.hasOutput('DlmPolicyArn', {});
    template.hasOutput('ScheduleSummary', {});
    template.hasOutput('BackupSummary', {});
  });
});
```

- [ ] **Step 3: Run tests — expect all to pass**

```bash
npm test -- --testPathPattern=automation-stack 2>&1
```

Expected: all green. If any fail, inspect with `console.log(JSON.stringify(template.toJSON(), null, 2))` inside the failing test to see the actual CloudFormation resource properties.

- [ ] **Step 4: Commit**

```bash
git add test/automation-stack.test.ts
git commit -m "test: update automation-stack tests to match current schedule config"
```

---

## Task 2: Delete the 4 orphaned log groups from AWS

**Why this is required:** The 4 groups (`/cloud-init`, `/system`, `/container`, `/state-changes`) exist in AWS but are no longer tracked by the `YouTrackStack` CloudFormation stack (they were removed with `DELETE_SKIPPED` in today's deploy). If CDK tries to `CreateLogGroup` for an existing group name, CloudFormation throws `ResourceAlreadyExistsException` and rolls the stack back. They must be deleted first so CDK can create and own them cleanly.

The groups contain only diagnostic data from the last 5 days — not business data. It's safe to delete.

- [ ] **Step 1: Delete all 4 orphaned log groups**

```bash
aws logs delete-log-group --log-group-name /aws/ec2/youtrack/cloud-init --region eu-west-1
aws logs delete-log-group --log-group-name /aws/ec2/youtrack/system --region eu-west-1
aws logs delete-log-group --log-group-name /aws/ec2/youtrack/container --region eu-west-1
aws logs delete-log-group --log-group-name /aws/ec2/youtrack/state-changes --region eu-west-1
```

Each command returns no output on success.

- [ ] **Step 2: Verify all 4 are gone**

```bash
aws logs describe-log-groups --region eu-west-1 \
  --query "logGroups[?contains(logGroupName, 'youtrack')].[logGroupName]" --output table 2>&1
```

Expected: only `/aws/ssm/YouTrack` remains.

---

## Task 3: Add 4 log groups to YouTrackStack

**Files:**
- Modify: `lib/youtrack-stack.ts`

- [ ] **Step 1: Add `events` import**

The file already imports `logs`. Add `events` to the imports block (replace the existing 6 import lines at the top of the file):

```typescript
import * as cdk from 'aws-cdk-lib';
import { Construct } from 'constructs';
import * as ec2 from 'aws-cdk-lib/aws-ec2';
import * as iam from 'aws-cdk-lib/aws-iam';
import * as logs from 'aws-cdk-lib/aws-logs';
import * as events from 'aws-cdk-lib/aws-events';
import { SharedVpc, KeyStack, KeyPurpose } from '@vwg-community/vws-cdk';
```

- [ ] **Step 2: Add 4 log groups after the closing `});` of `ssmLogGroup` (around line 38)**

```typescript
    // CloudWatch log groups for instance observability
    // All encrypted with customer-managed KMS key (One.Cloud: no AWS-managed keys)
    // All removalPolicy: RETAIN — preserves logs if stack is updated or destroyed
    const cloudInitLogGroup = new logs.LogGroup(this, 'CloudInitLogs', {
      logGroupName: '/aws/ec2/youtrack/cloud-init',
      encryptionKey: appKey,
      retention: logs.RetentionDays.ONE_MONTH,
      removalPolicy: cdk.RemovalPolicy.RETAIN,
    });

    const systemLogGroup = new logs.LogGroup(this, 'SystemLogs', {
      logGroupName: '/aws/ec2/youtrack/system',
      encryptionKey: appKey,
      retention: logs.RetentionDays.THREE_MONTHS,
      removalPolicy: cdk.RemovalPolicy.RETAIN,
    });

    const containerLogGroup = new logs.LogGroup(this, 'ContainerLogs', {
      logGroupName: '/aws/ec2/youtrack/container',
      encryptionKey: appKey,
      retention: logs.RetentionDays.THREE_MONTHS,
      removalPolicy: cdk.RemovalPolicy.RETAIN,
    });

    const stateChangeLogGroup = new logs.LogGroup(this, 'StateChangeLogs', {
      logGroupName: '/aws/ec2/youtrack/state-changes',
      encryptionKey: appKey,
      retention: logs.RetentionDays.SIX_MONTHS,
      removalPolicy: cdk.RemovalPolicy.RETAIN,
    });
```

- [ ] **Step 3: Verify TypeScript compiles**

```bash
npm run build 2>&1
```

Expected: no errors.

---

## Task 4: Add IAM permissions for CW Agent and Docker awslogs

**Files:**
- Modify: `lib/youtrack-stack.ts` (after the existing `logs:CreateLogStream` / `logs:PutLogEvents` statement for `ssmLogGroup`)

- [ ] **Step 1: Insert two new policy statements after the existing SSM log group statement**

After the closing `});` of the `instanceRole.addToPolicy` block that references `ssmLogGroup.logGroupArn`, add:

```typescript
    // CW Agent + Docker awslogs driver: write access to all 4 observability log groups
    instanceRole.addToPolicy(new iam.PolicyStatement({
      actions: [
        'logs:CreateLogStream',
        'logs:PutLogEvents',
        'logs:DescribeLogStreams',
      ],
      resources: [
        cloudInitLogGroup.logGroupArn,
        systemLogGroup.logGroupArn,
        containerLogGroup.logGroupArn,
        stateChangeLogGroup.logGroupArn,
      ],
    }));

    // CW Agent metrics — resource '*' is an AWS requirement, cannot be scoped further
    instanceRole.addToPolicy(new iam.PolicyStatement({
      actions: ['cloudwatch:PutMetricData'],
      resources: ['*'],
    }));
```

- [ ] **Step 2: Verify TypeScript compiles**

```bash
npm run build 2>&1
```

Expected: no errors.

---

## Task 5: Update UserData — awslogs flags on docker run + CW Agent install

**Files:**
- Modify: `lib/youtrack-stack.ts` (the `userData.addCommands(...)` block, currently lines ~100–167)

- [ ] **Step 1: Replace the full `userData.addCommands(...)` block**

Find the existing `const userData = ec2.UserData.forLinux();` and `userData.addCommands(` call and replace the entire block with:

```typescript
    const userData = ec2.UserData.forLinux();
    userData.addCommands(
      '#!/bin/bash',
      'set -euxo pipefail',
      '',
      '# Install Docker',
      'yum update -y',
      'yum install -y docker',
      'systemctl start docker',
      'systemctl enable docker',
      'usermod -aG docker ec2-user',
      '',
      '# Configure EBS data volume',
      'for i in {1..30}; do',
      '  if [ -e /dev/sdf ]; then break; fi',
      '  echo "Waiting for /dev/sdf to be available..."',
      '  sleep 1',
      'done',
      '',
      'if ! blkid /dev/sdf; then',
      '  echo "Formatting /dev/sdf as ext4"',
      '  mkfs -t ext4 /dev/sdf',
      'else',
      '  echo "/dev/sdf already formatted, skipping format"',
      'fi',
      '',
      'mkdir -p /var/youtrack-data',
      '',
      'if ! grep -q "/dev/sdf" /etc/fstab; then',
      '  echo "/dev/sdf /var/youtrack-data ext4 defaults,nofail 0 2" >> /etc/fstab',
      'fi',
      '',
      'mount -a',
      '',
      'mkdir -p /var/youtrack-data/{data,conf,logs,backups}',
      '',
      '# Set ownership and permissions for YouTrack container (UID/GID 13001)',
      'chown -R 13001:13001 /var/youtrack-data',
      'chmod -R 755 /var/youtrack-data',
      '',
      '# Login to ECR',
      'aws ecr get-login-password --region eu-west-1 | \\',
      '  docker login --username AWS --password-stdin \\',
      '  640664844884.dkr.ecr.eu-west-1.amazonaws.com',
      '',
      '# Run YouTrack container with CloudWatch log driver',
      'docker run -d --name youtrack --restart=always \\',
      '  --log-driver=awslogs \\',
      '  --log-opt awslogs-region=eu-west-1 \\',
      '  --log-opt awslogs-group=/aws/ec2/youtrack/container \\',
      '  --log-opt awslogs-stream=youtrack \\',
      '  -p 8080:8080 \\',
      '  -v /var/youtrack-data/data:/opt/youtrack/data \\',
      '  -v /var/youtrack-data/conf:/opt/youtrack/conf \\',
      '  -v /var/youtrack-data/logs:/opt/youtrack/logs \\',
      '  -v /var/youtrack-data/backups:/opt/youtrack/backups \\',
      '  640664844884.dkr.ecr.eu-west-1.amazonaws.com/youtrack:latest',
      '',
      '# Internal backup cron job (daily 2AM UTC)',
      "cat > /etc/cron.d/youtrack-backup << 'EOF'",
      '0 2 * * * root docker exec youtrack java -jar /opt/youtrack/lib/hub.jar backup',
      'EOF',
      'chmod 0644 /etc/cron.d/youtrack-backup',
      '',
      '# Install and configure CloudWatch Agent',
      'yum install -y amazon-cloudwatch-agent',
      "cat > /opt/aws/amazon-cloudwatch-agent/etc/amazon-cloudwatch-agent.json << 'CWEOF'",
      '{',
      '  "logs": {',
      '    "logs_collected": {',
      '      "files": {',
      '        "collect_list": [',
      '          {',
      '            "file_path": "/var/log/cloud-init-output.log",',
      '            "log_group_name": "/aws/ec2/youtrack/cloud-init",',
      '            "log_stream_name": "{instance_id}",',
      '            "timezone": "UTC"',
      '          },',
      '          {',
      '            "file_path": "/var/log/messages",',
      '            "log_group_name": "/aws/ec2/youtrack/system",',
      '            "log_stream_name": "{instance_id}",',
      '            "timezone": "UTC"',
      '          }',
      '        ]',
      '      }',
      '    }',
      '  }',
      '}',
      'CWEOF',
      'systemctl enable amazon-cloudwatch-agent',
      'systemctl start amazon-cloudwatch-agent',
      '',
      'echo "YouTrack deployment complete at $(date)" > /var/log/youtrack-setup.log'
    );
```

> **Heredoc note:** Both heredocs use single-quoted delimiters (`'EOF'`, `'CWEOF'`) to prevent shell from expanding anything inside. The `{instance_id}` in the CW Agent config is a CW Agent placeholder — not a shell variable — but single-quoting makes intent explicit and avoids surprises.

- [ ] **Step 2: Verify TypeScript compiles**

```bash
npm run build 2>&1
```

Expected: no errors.

---

## Task 6: Add EventBridge state change rule

**Files:**
- Modify: `lib/youtrack-stack.ts` (after the `CfnVolumeAttachment` block, before the Outputs section)

- [ ] **Step 1: Add resource policy and CfnRule after the volume attachment block**

After the closing `});` of `YouTrackDataVolumeAttachment`, insert:

```typescript
    // Resource policy: allow EventBridge to write state-change events to CloudWatch Logs.
    // CfnResourcePolicy (L1) is used directly — the L2 CloudWatchLogGroup events target
    // creates a Lambda-backed Custom Resource which is blocked by the One.Cloud Lambda SCP.
    new logs.CfnResourcePolicy(this, 'EventBridgeLogGroupPolicy', {
      policyName: 'YouTrackEventBridgeToCloudWatchLogs',
      policyDocument: JSON.stringify({
        Version: '2012-10-17',
        Statement: [
          {
            Effect: 'Allow',
            Principal: { Service: 'events.amazonaws.com' },
            Action: ['logs:CreateLogStream', 'logs:PutLogEvents'],
            Resource: `${stateChangeLogGroup.logGroupArn}:*`,
            Condition: {
              ArnEquals: {
                'aws:SourceArn': `arn:aws:events:${this.region}:${this.account}:rule/*`,
              },
            },
          },
        ],
      }),
    });

    // EventBridge rule: capture every EC2 state change for this instance.
    // Healthy morning: stopped → pending → running
    // Failed morning:  pending → stopped  (no 'running' = immediate failure signal in CloudWatch)
    // CfnRule (L1) targets the log group ARN directly — no Lambda Custom Resource needed.
    new events.CfnRule(this, 'InstanceStateChangeRule', {
      description: 'Log EC2 state changes for YouTrack instance to CloudWatch',
      state: 'ENABLED',
      eventPattern: {
        source: ['aws.ec2'],
        'detail-type': ['EC2 Instance State-change Notification'],
        detail: {
          'instance-id': [this.instance.instanceId],
        },
      },
      targets: [
        {
          id: 'CloudWatchLogsTarget',
          arn: stateChangeLogGroup.logGroupArn,
        },
      ],
    });
```

- [ ] **Step 2: Verify TypeScript compiles**

```bash
npm run build 2>&1
```

Expected: no errors.

- [ ] **Step 3: Synthesise to validate the complete stack**

```bash
NODE_TLS_REJECT_UNAUTHORIZED=0 cdk synth YouTrackStack 2>&1 | grep -E "AWS::Logs::LogGroup|AWS::Events::Rule|AWS::Logs::ResourcePolicy"
```

Expected output includes one line each for:
- `AWS::Logs::LogGroup` (5 total: SSM + 4 new)
- `AWS::Events::Rule`
- `AWS::Logs::ResourcePolicy`

- [ ] **Step 4: Commit**

```bash
git add lib/youtrack-stack.ts
git commit -m "feat(youtrack): restore CloudWatch logging — 4 log groups, CW Agent, awslogs, state-change rule"
```

---

## Task 7: Deploy YouTrackStack

- [ ] **Step 1: Deploy**

```bash
NODE_TLS_REJECT_UNAUTHORIZED=0 cdk deploy YouTrackStack --require-approval never 2>&1
```

Expected: `✅  YouTrackStack` with no errors. CloudFormation will:
- Create the 4 log groups (they were deleted in Task 2)
- Update the IAM policy (restores container log group permission)
- Create the EventBridge rule and log group resource policy
- Stage the new UserData (does **not** reboot the current instance)

The running container is still broken at this point — fixed in Tasks 8 and 9.

- [ ] **Step 2: Confirm IAM policy now includes container log group**

```bash
aws iam get-role-policy \
  --role-name YouTrackStack-YouTrackInstanceRole225D36F2-bVSI35UnaBLi \
  --policy-name YouTrackInstanceRoleDefaultPolicyD8438CF6 \
  --region eu-west-1 \
  --query 'PolicyDocument.Statement[*].Resource' 2>&1
```

Expected: output includes `/aws/ec2/youtrack/container` ARN among the resources.

---

## Task 8: SSM fix — recreate container with awslogs flags

Open an interactive SSM session and run the commands below. Expect ~3 minutes of YouTrack downtime while the container restarts and initialises.

- [ ] **Step 1: Open interactive SSM session**

```bash
aws ssm start-session --target i-07f47d6f9108e5bb6 --region eu-west-1
```

- [ ] **Step 2: Paste these commands in the SSM session**

```bash
# Stop and remove the old container (created without awslogs flags)
docker stop youtrack
docker rm youtrack

# Re-authenticate to ECR (token may have expired)
aws ecr get-login-password --region eu-west-1 | \
  docker login --username AWS --password-stdin \
  640664844884.dkr.ecr.eu-west-1.amazonaws.com

# Recreate container with awslogs log driver
docker run -d --name youtrack --restart=always \
  --log-driver=awslogs \
  --log-opt awslogs-region=eu-west-1 \
  --log-opt awslogs-group=/aws/ec2/youtrack/container \
  --log-opt awslogs-stream=youtrack \
  -p 8080:8080 \
  -v /var/youtrack-data/data:/opt/youtrack/data \
  -v /var/youtrack-data/conf:/opt/youtrack/conf \
  -v /var/youtrack-data/logs:/opt/youtrack/logs \
  -v /var/youtrack-data/backups:/opt/youtrack/backups \
  640664844884.dkr.ecr.eu-west-1.amazonaws.com/youtrack:latest

# Verify it started
docker ps | grep youtrack
```

Expected: `docker ps` shows the youtrack container with status `Up X seconds`.

---

## Task 9: SSM fix — install CloudWatch Agent on running instance

Continue in the same SSM session from Task 8 (or open a new one with the same command).

- [ ] **Step 1: Install CW Agent**

```bash
yum install -y amazon-cloudwatch-agent
```

- [ ] **Step 2: Write the CW Agent config**

```bash
cat > /opt/aws/amazon-cloudwatch-agent/etc/amazon-cloudwatch-agent.json << 'CWEOF'
{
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
}
CWEOF
```

- [ ] **Step 3: Enable and start CW Agent**

```bash
systemctl enable amazon-cloudwatch-agent
systemctl start amazon-cloudwatch-agent
systemctl is-active amazon-cloudwatch-agent
```

Expected: `active`

- [ ] **Step 4: Exit SSM session**

```bash
exit
```

---

## Task 10: Verify end-to-end

- [ ] **Step 1: Check container logs in CloudWatch (wait ~2 min after container start)**

```bash
aws logs get-log-events \
  --log-group-name /aws/ec2/youtrack/container \
  --log-stream-name youtrack \
  --region eu-west-1 \
  --limit 20 \
  --query 'events[*].message' 2>&1
```

Expected: YouTrack JVM startup messages.

- [ ] **Step 2: Check system logs are flowing**

```bash
aws logs describe-log-streams \
  --log-group-name /aws/ec2/youtrack/system \
  --region eu-west-1 \
  --query 'logStreams[*].[logStreamName,lastIngestionTime]' 2>&1
```

Expected: a log stream named after the instance ID with a recent `lastIngestionTime`.

- [ ] **Step 3: Verify YouTrack UI loads via SSM port-forward**

In a new terminal:
```bash
aws ssm start-session --target i-07f47d6f9108e5bb6 --region eu-west-1 \
  --document-name AWS-StartPortForwardingSession \
  --parameters '{"portNumber":["8080"],"localPortNumber":["8484"]}'
```

Open `http://localhost:8484` in browser. Expected: YouTrack login page (not setup wizard — EBS data persists).

- [ ] **Step 4: Final push**

```bash
git push origin main
```
