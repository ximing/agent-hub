import { pool } from '../db/index.js';
import { AppError } from '../errors.js';
import { createAccount } from './auth.service.js';

async function main(): Promise<number> {
  const displayName = process.env.INIT_ACCOUNT_DISPLAY_NAME?.trim() ?? '';
  const password = process.env.INIT_ACCOUNT_PASSWORD ?? '';
  if (displayName.length === 0 || password.length < 8) {
    console.error('INIT_ACCOUNT_DISPLAY_NAME and INIT_ACCOUNT_PASSWORD (min 8 characters) are required');
    return 1;
  }
  try {
    const account = await createAccount({ displayName, password });
    console.log(`created account ${account.id}`);
    return 0;
  } catch (error) {
    if (error instanceof AppError && error.code === 'CONFLICT') {
      console.log('account already exists');
      return 0;
    }
    console.error('init account failed');
    return 1;
  }
}

const code = await main();
await pool.end();
process.exit(code);
