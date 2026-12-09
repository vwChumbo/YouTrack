import * as cdk from 'aws-cdk-lib';
import * as s3 from 'aws-cdk-lib/aws-s3';
import { Construct } from 'constructs';
import { KeyStack, KeyPurpose } from '@vwg-community/vws-cdk';

/**
 * Scratch bucket for the transcribe-meeting skill: audio in, Transcribe JSON out.
 * The skill deletes its objects after each run; the 7-day expiry catches aborted runs.
 */
export class TranscriptionStack extends cdk.Stack {
  constructor(scope: Construct, id: string, props?: cdk.StackProps) {
    super(scope, id, props);

    cdk.Tags.of(this).add('Environment', 'production');
    cdk.Tags.of(this).add('Project', 'Transcription');
    cdk.Tags.of(this).add('ManagedBy', 'CDK');
    cdk.Tags.of(this).add('Owner', 'a2i5giv');
    cdk.Tags.of(this).add('Purpose', 'Meeting-Transcription');

    const appKey = KeyStack.getKeyFromLookup(this, 'AppKeyLookup', KeyPurpose.APP_PROD);

    const bucket = new s3.Bucket(this, 'TranscriptionBucket', {
      encryption: s3.BucketEncryption.KMS,
      encryptionKey: appKey,
      bucketKeyEnabled: true,
      blockPublicAccess: s3.BlockPublicAccess.BLOCK_ALL,
      enforceSSL: true,
      lifecycleRules: [{ expiration: cdk.Duration.days(7) }],
      removalPolicy: cdk.RemovalPolicy.RETAIN,
    });

    new cdk.CfnOutput(this, 'BucketName', { value: bucket.bucketName });
    new cdk.CfnOutput(this, 'KeyArn', { value: appKey.keyArn });
  }
}
