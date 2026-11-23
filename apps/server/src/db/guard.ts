export type DatabaseTarget = {
  host: string;
  port: number;
  user: string;
  database: string;
};

const TEST_DATABASE = 'agent_hub_test';
const TEST_USER = 'agent_hub_test_user';
const PROD_DATABASE = 'agent_hub_prod';
const TEST_BUCKET = 'agent-hub-test';
const PROD_BUCKET = 'agent-hub-prod';

function mentionsInwit(value: string): boolean {
  return value.toLowerCase().includes('inwit');
}

function mentionsProd(value: string): boolean {
  return /(^|[/_.:-])prod(uction)?([/_.:-]|$)/i.test(value);
}

export function assertDatabaseAllowed(
  target: DatabaseTarget,
  env: 'development' | 'test' | 'production',
): void {
  if (!target.host.trim() || !target.user.trim() || !target.database.trim()) {
    throw new Error('PG_HOST, PG_USER, and PG_DATABASE are required');
  }
  if (mentionsInwit(target.database) || mentionsInwit(target.user) || mentionsInwit(target.host)) {
    throw new Error('Refusing a database target that references inwit');
  }
  if (env === 'production') {
    if (target.database !== PROD_DATABASE) {
      throw new Error(`Production must use database ${PROD_DATABASE}`);
    }
    return;
  }
  if (target.database !== TEST_DATABASE) {
    throw new Error(`Development and test must use database ${TEST_DATABASE}`);
  }
  if (target.user !== TEST_USER) {
    throw new Error(`Development and test must use user ${TEST_USER}`);
  }
  if (mentionsProd(target.database)) {
    throw new Error('Development and test refuse a production database');
  }
}

export function assertStorageBucket(bucket: string, env: 'development' | 'test' | 'production'): void {
  if (mentionsInwit(bucket)) {
    throw new Error('Refusing an S3 bucket that references inwit');
  }
  if (env === 'production') {
    if (bucket !== PROD_BUCKET) throw new Error(`Production must use S3 bucket ${PROD_BUCKET}`);
    return;
  }
  if (bucket !== TEST_BUCKET) {
    throw new Error(`Development and test must use S3 bucket ${TEST_BUCKET}`);
  }
}
