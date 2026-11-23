import { describe, expect, it } from 'vitest';
import { assertDatabaseAllowed, assertStorageBucket, type DatabaseTarget } from './guard.js';

const remoteTest: DatabaseTarget = {
  host: '222.128.65.91',
  port: 25432,
  user: 'agent_hub_test_user',
  database: 'agent_hub_test',
};

describe('assertDatabaseAllowed', () => {
  it('accepts the remote agent hub test database', () => {
    expect(() => assertDatabaseAllowed(remoteTest, 'development')).not.toThrow();
    expect(() => assertDatabaseAllowed(remoteTest, 'test')).not.toThrow();
  });

  it('refuses inwit, the wrong database, and a test target in production', () => {
    expect(() => assertDatabaseAllowed({ ...remoteTest, database: 'inwit_test' }, 'test')).toThrow(/inwit/);
    expect(() => assertDatabaseAllowed({ ...remoteTest, user: 'inwit_test_user' }, 'test')).toThrow(/inwit/);
    expect(() => assertDatabaseAllowed({ ...remoteTest, database: 'agent_hub_prod' }, 'test')).toThrow(
      /agent_hub_test/,
    );
    expect(() => assertDatabaseAllowed(remoteTest, 'production')).toThrow(/agent_hub_prod/);
    expect(() =>
      assertDatabaseAllowed(
        { host: '222.128.65.91', port: 25432, user: 'agent_hub_prod_user', database: 'agent_hub_prod' },
        'production',
      ),
    ).not.toThrow();
  });
});

describe('assertStorageBucket', () => {
  it('keeps test and production buckets apart', () => {
    expect(() => assertStorageBucket('agent-hub-test', 'development')).not.toThrow();
    expect(() => assertStorageBucket('agent-hub-test', 'test')).not.toThrow();
    expect(() => assertStorageBucket('agent-hub-prod', 'test')).toThrow(/agent-hub-test/);
    expect(() => assertStorageBucket('inwit-dev', 'development')).toThrow(/inwit/);
    expect(() => assertStorageBucket('agent-hub-prod', 'production')).not.toThrow();
    expect(() => assertStorageBucket('agent-hub-test', 'production')).toThrow(/agent-hub-prod/);
  });
});
