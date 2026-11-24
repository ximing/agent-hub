import { deviceSchema, type Device } from '@agent-hub/dto';
import { and, asc, eq } from 'drizzle-orm';
import { db } from '../db/index.js';
import type { DeviceRow } from '../db/schema.js';
import { devices } from '../db/schema.js';
import { toIso } from '../http/parse.js';

export async function createDevice(userId: string, name: string): Promise<Device> {
  const [row] = await db.insert(devices).values({ userId, name }).returning();
  if (!row) throw new Error('device insert returned no row');
  return toDevice(row);
}

export async function listDevices(userId: string): Promise<Device[]> {
  const rows = await db.select().from(devices).where(eq(devices.userId, userId)).orderBy(asc(devices.createdAt));
  return rows.map((row) => toDevice(row));
}

export async function getOwnedDevice(userId: string, id: string): Promise<DeviceRow | undefined> {
  const [row] = await db
    .select()
    .from(devices)
    .where(and(eq(devices.id, id), eq(devices.userId, userId)))
    .limit(1);
  return row;
}

export async function touchDevice(userId: string, deviceId: string): Promise<void> {
  await db
    .update(devices)
    .set({ lastSeenAt: new Date() })
    .where(and(eq(devices.id, deviceId), eq(devices.userId, userId)));
}

export async function setDeviceCredential(userId: string, deviceId: string, credentialId: string): Promise<void> {
  await db
    .update(devices)
    .set({ credentialId })
    .where(and(eq(devices.id, deviceId), eq(devices.userId, userId)));
}

export async function clearDeviceCredential(userId: string, deviceId: string): Promise<void> {
  await db
    .update(devices)
    .set({ credentialId: null })
    .where(and(eq(devices.id, deviceId), eq(devices.userId, userId)));
}

export function toDevice(row: DeviceRow): Device {
  return deviceSchema.parse({
    id: row.id,
    userId: row.userId,
    name: row.name,
    credentialId: row.credentialId,
    lastSeenAt: row.lastSeenAt ? toIso(row.lastSeenAt) : null,
    createdAt: toIso(row.createdAt),
  });
}
