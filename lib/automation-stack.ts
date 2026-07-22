import * as cdk from 'aws-cdk-lib';
import { Construct } from 'constructs';
import * as scheduler from 'aws-cdk-lib/aws-scheduler';
import * as iam from 'aws-cdk-lib/aws-iam';
import * as dlm from 'aws-cdk-lib/aws-dlm';

export interface AutomationStackProps extends cdk.StackProps {
  // Instance ID must be provided (CustomResource not available due to Lambda SCP)
  readonly instanceId: string;
}

export class AutomationStack extends cdk.Stack {
  constructor(scope: Construct, id: string, props: AutomationStackProps) {
    super(scope, id, props);

    // Add compliance tags
    cdk.Tags.of(this).add('Environment', 'production');
    cdk.Tags.of(this).add('Project', 'YouTrack');
    cdk.Tags.of(this).add('ManagedBy', 'CDK');
    cdk.Tags.of(this).add('Owner', 'a2i5giv');
    cdk.Tags.of(this).add('Purpose', 'Automation');

    // Use provided instance ID
    // Note: CustomResource lookup not available due to One.Cloud Lambda SCP restrictions
    // Instance ID must be updated manually if instance is replaced
    const instanceId = props.instanceId;

    // IAM role for Start Schedule
    const startRole = new iam.Role(this, 'YouTrackStartRole', {
      assumedBy: new iam.ServicePrincipal('scheduler.amazonaws.com'),
      description: 'Role for EventBridge Scheduler to start YouTrack EC2 instance',
    });

    startRole.addToPolicy(new iam.PolicyStatement({
      actions: ['ec2:StartInstances'],
      resources: [
        `arn:aws:ec2:${this.region}:${this.account}:instance/*`,
      ],
      conditions: {
        'StringEquals': {
          'ec2:ResourceTag/Project': 'YouTrack',
        },
      },
    }));

    // KMS permissions required for EC2 to create grants when starting instances
    // with encrypted EBS volumes. Without these, scheduler can call StartInstances
    // but EC2 service cannot decrypt the volumes.
    startRole.addToPolicy(new iam.PolicyStatement({
      actions: [
        'kms:CreateGrant',
        'kms:Decrypt',
        'kms:DescribeKey',
        'kms:GenerateDataKeyWithoutPlaintext',
        'kms:ReEncrypt*',
      ],
      resources: [
        `arn:aws:kms:${this.region}:${this.account}:key/200688f6-a9eb-4c64-a0d7-940b143496cd`,
      ],
    }));

    // IAM role for Stop Schedule
    const stopRole = new iam.Role(this, 'YouTrackStopRole', {
      assumedBy: new iam.ServicePrincipal('scheduler.amazonaws.com'),
      description: 'Role for EventBridge Scheduler to stop YouTrack EC2 instance',
    });

    stopRole.addToPolicy(new iam.PolicyStatement({
      actions: ['ec2:StopInstances'],
      resources: [
        `arn:aws:ec2:${this.region}:${this.account}:instance/*`,
      ],
      conditions: {
        'StringEquals': {
          'ec2:ResourceTag/Project': 'YouTrack',
        },
      },
    }));

    // Start schedule: Monday-Friday at 06:00 UTC
    // 06:00 UTC = 06:00 WET (winter, UTC+0) = 2h before 8am work start
    // 06:00 UTC = 07:00 WEST (summer, UTC+1) = 1h before 8am work start
    // Using 06:00 UTC ensures at least 1h buffer regardless of DST
    const startSchedule = new scheduler.CfnSchedule(this, 'YouTrackStartSchedule', {
      name: 'youtrack-start-schedule',
      description: 'Start YouTrack EC2 instance Mon-Fri at 06:00 UTC (1-2h before work)',
      scheduleExpression: 'cron(0 6 ? * MON-FRI *)',
      scheduleExpressionTimezone: 'UTC',
      flexibleTimeWindow: {
        mode: 'OFF',
      },
      target: {
        arn: 'arn:aws:scheduler:::aws-sdk:ec2:startInstances',
        roleArn: startRole.roleArn,
        input: JSON.stringify({
          InstanceIds: [instanceId],
        }),
        retryPolicy: {
          maximumRetryAttempts: 3,
          maximumEventAgeInSeconds: 300,
        },
      },
    });

    // Backup start schedule: 06:30 UTC — retries if primary failed
    // StartInstances is idempotent: no-op if instance is already running
    new scheduler.CfnSchedule(this, 'YouTrackStartScheduleBackup', {
      name: 'youtrack-start-schedule-backup',
      description: 'Backup start for YouTrack EC2 instance Mon-Fri at 06:30 UTC',
      scheduleExpression: 'cron(30 6 ? * MON-FRI *)',
      scheduleExpressionTimezone: 'UTC',
      flexibleTimeWindow: {
        mode: 'OFF',
      },
      target: {
        arn: 'arn:aws:scheduler:::aws-sdk:ec2:startInstances',
        roleArn: startRole.roleArn,
        input: JSON.stringify({
          InstanceIds: [instanceId],
        }),
        retryPolicy: {
          maximumRetryAttempts: 3,
          maximumEventAgeInSeconds: 300,
        },
      },
    });

    // Stop schedule: Monday-Friday at 19:00 UTC (7 PM WET / 8 PM WEST)
    const stopSchedule = new scheduler.CfnSchedule(this, 'YouTrackStopSchedule', {
      name: 'youtrack-stop-schedule',
      description: 'Stop YouTrack EC2 instance Mon-Fri at 7 PM UTC',
      scheduleExpression: 'cron(0 19 ? * MON-FRI *)',
      scheduleExpressionTimezone: 'UTC',
      flexibleTimeWindow: {
        mode: 'OFF',
      },
      target: {
        arn: 'arn:aws:scheduler:::aws-sdk:ec2:stopInstances',
        roleArn: stopRole.roleArn,
        input: JSON.stringify({
          InstanceIds: [instanceId],
        }),
        retryPolicy: {
          maximumRetryAttempts: 3,
          maximumEventAgeInSeconds: 300,
        },
      },
    });

    // IAM role for DLM
    const dlmRole = new iam.Role(this, 'DlmLifecycleRole', {
      assumedBy: new iam.ServicePrincipal('dlm.amazonaws.com'),
      description: 'Role for DLM to manage EBS snapshots',
    });

    dlmRole.addToPolicy(new iam.PolicyStatement({
      actions: [
        'ec2:CreateSnapshot',
        'ec2:CreateSnapshots',
        'ec2:DeleteSnapshot',
        'ec2:DescribeVolumes',
        'ec2:DescribeSnapshots',
        'ec2:DescribeInstances',
      ],
      resources: ['*'], // DLM requires * for describe operations
    }));

    dlmRole.addToPolicy(new iam.PolicyStatement({
      actions: ['ec2:CreateTags'],
      resources: [
        `arn:aws:ec2:${this.region}::snapshot/*`,
      ],
    }));

    // DLM Lifecycle Policy for weekly snapshots
    const dlmPolicy = new dlm.CfnLifecyclePolicy(this, 'YouTrackSnapshotPolicy', {
      description: 'Weekly EBS snapshots for YouTrack data volume',
      state: 'ENABLED',
      executionRoleArn: dlmRole.roleArn,
      policyDetails: {
        resourceTypes: ['VOLUME'],
        targetTags: [
          {
            key: 'Backup',
            value: 'weekly-dlm',
          },
        ],
        schedules: [
          {
            name: 'Weekly Friday Backup',
            copyTags: true,
            createRule: {
              cronExpression: 'cron(30 19 ? * FRI *)',
            },
            retainRule: {
              count: 4,
            },
            tagsToAdd: [
              {
                key: 'SnapshotType',
                value: 'Automated',
              },
              {
                key: 'CreatedBy',
                value: 'DLM',
              },
            ],
          },
        ],
      },
    });

    // Note: ECR Lifecycle Policy cannot be managed by CDK due to Lambda SCP restrictions
    // To manage ECR lifecycle policy manually, use AWS CLI:
    // aws ecr put-lifecycle-policy --repository-name youtrack --lifecycle-policy-text file://ecr-lifecycle-policy.json --region eu-west-1

    // Stack outputs
    new cdk.CfnOutput(this, 'StartScheduleArn', {
      value: startSchedule.attrArn,
      description: 'ARN of the start schedule',
    });

    new cdk.CfnOutput(this, 'StopScheduleArn', {
      value: stopSchedule.attrArn,
      description: 'ARN of the stop schedule',
    });

    new cdk.CfnOutput(this, 'DlmPolicyArn', {
      value: dlmPolicy.attrArn,
      description: 'ARN of the DLM lifecycle policy',
    });

    new cdk.CfnOutput(this, 'ScheduleSummary', {
      value: 'Mon-Fri: Start at 06:00 UTC (+ backup 06:30), Stop at 19:00 UTC',
      description: 'Schedule summary',
    });

    new cdk.CfnOutput(this, 'BackupSummary', {
      value: 'Weekly snapshots on Friday at 19:30 UTC, retaining 4 snapshots',
      description: 'Backup policy summary',
    });

    new cdk.CfnOutput(this, 'InstanceId', {
      value: instanceId,
      description: 'YouTrack EC2 instance ID',
    });

    new cdk.CfnOutput(this, 'Note', {
      value: 'ECR lifecycle policy must be managed manually via AWS CLI due to Lambda SCP restrictions',
      description: 'ECR lifecycle note',
    });
  }
}
