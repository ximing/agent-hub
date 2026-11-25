import { randomUUID } from 'node:crypto';
import { bindingManagementPageSchema, bindingSchema } from '@agent-hub/dto';
import type { FastifyInstance } from 'fastify';
import type { Pool } from 'pg';
import { afterAll, beforeAll, beforeEach, describe, expect, it } from 'vitest';
let app: FastifyInstance; let pool: Pool;
beforeAll(async () => {
  pool = (await import('../db/index.js')).pool;
  await (await import('../db/migrator.js')).applyMigrations();
  app = await (await import('../app.js')).buildApp();
});
afterAll(async () => { await app?.close(); await pool?.end(); });
beforeEach(async () => { await pool.query('truncate table users restart identity cascade'); });
async function world(name: string) {
  await (await import('../auth/auth.service.js')).createAccount({ displayName:name, password:'test-password-1' });
  const login = await app.inject({method:'POST',url:'/api/v1/auth/login',payload:{displayName:name,password:'test-password-1'}});
  const session = login.json().token as string;
  const device = await send(session,'POST','/api/v1/devices',{name:'test-mac'}); const deviceId = device.json().id as string;
  const issue = await send(session,'POST','/api/v1/auth/access-tokens',{deviceId,label:'test'}); const token = issue.json().token as string;
  const asset = await send(token,'POST','/api/v1/assets',{kind:'skill',slug:'sample',title:'Literal %_ 中文'}); const assetId = asset.json().id as string;
  const body = {assetId,scope:'user',projectId:null,targets:[{product:'claude',surface:'user',nativeEntry:'skill'},{product:'codex',surface:'user',nativeEntry:'skill'}],revisionSelector:{kind:'followLatest',revisionId:null},enabled:true,generation:'0',requiredSemantics:null};
  return {token,deviceId,assetId,body};
}
function send(token:string,method:'GET'|'POST'|'PATCH'|'DELETE'|'PUT',url:string,payload?:unknown,extra:Record<string,string>={}) {
  return app.inject({method,url,headers:{authorization:`Bearer ${token}`,...(payload===undefined?{}:{'content-type':'application/json'}),...extra},...(payload===undefined?{}:{payload:JSON.stringify(payload)})});
}
describe('cloud binding management', () => {
  it('lists unsubscribed bindings with full targets, literal search and subscription absence', async () => {
    const w=await world('list'); expect((await send(w.token,'POST','/api/v1/bindings',w.body)).statusCode).toBe(201);
    const response=await send(w.token,'GET',`/api/v1/bindings?deviceId=${w.deviceId}&product=codex&q=%25_`);expect(response.statusCode).toBe(200);
    const page=bindingManagementPageSchema.parse(response.json());expect(page.total).toBe(1);expect(page.items[0]?.binding.targets).toHaveLength(2);expect(page.items[0]?.subscription).toBeNull();expect(page.deviceId).toBe(w.deviceId);
    expect((await send(w.token,'GET','/api/v1/bindings?q=does-not-exist')).json().total).toBe(0);
  });
  it('isolates owners and validates requested devices, assets and projects', async () => {
    const w=await world('owner');await send(w.token,'POST','/api/v1/bindings',w.body);const other=await world('other');
    expect((await send(other.token,'GET','/api/v1/bindings')).json().total).toBe(0);
    for(const query of [`deviceId=${w.deviceId}`,`assetId=${w.assetId}`,`projectId=${randomUUID()}`]) expect((await send(other.token,'GET',`/api/v1/bindings?${query}`)).statusCode).toBe(404);
  });
  it('paginates binding units and detects snapshot invalidation', async () => {
    const w=await world('pages');for(let i=0;i<3;i++) expect((await send(w.token,'POST','/api/v1/bindings',w.body)).statusCode).toBe(201);
    const one=bindingManagementPageSchema.parse((await send(w.token,'GET','/api/v1/bindings?limit=1')).json());expect(one.total).toBe(3);expect(one.nextCursor).toBe('1');
    const two=bindingManagementPageSchema.parse((await send(w.token,'GET',`/api/v1/bindings?limit=1&cursor=1&snapshotCursor=${one.snapshotCursor}`)).json());expect(two.items[0]?.binding.id).not.toBe(one.items[0]?.binding.id);
    await send(w.token,'PATCH',`/api/v1/bindings/${one.items[0]!.binding.id}`,{baseGeneration:'1',enabled:false});
    const stale=await send(w.token,'GET',`/api/v1/bindings?limit=1&cursor=1&snapshotCursor=${one.snapshotCursor}`);expect(stale.statusCode).toBe(409);expect(stale.json().error.details.reason).toBe('BINDING_LIST_STALE');
    expect((await send(w.token,'GET','/api/v1/bindings?cursor=1')).statusCode).toBe(400);
  });
  it('invalidates snapshots for asset metadata and cascade deletion', async () => {
    const w=await world('asset-changes');await send(w.token,'POST','/api/v1/bindings',w.body);
    const first=bindingManagementPageSchema.parse((await send(w.token,'GET','/api/v1/bindings')).json());
    expect((await send(w.token,'PATCH',`/api/v1/assets/${w.assetId}`,{title:'Renamed'})).statusCode).toBe(200);
    expect((await send(w.token,'GET',`/api/v1/bindings?snapshotCursor=${first.snapshotCursor}`)).statusCode).toBe(409);
    const second=bindingManagementPageSchema.parse((await send(w.token,'GET','/api/v1/bindings')).json());
    expect((await send(w.token,'DELETE',`/api/v1/assets/${w.assetId}`)).statusCode).toBe(204);
    expect((await send(w.token,'GET',`/api/v1/bindings?snapshotCursor=${second.snapshotCursor}`)).statusCode).toBe(409);
  });
  it('replays concurrent creates without duplicate records or sync events', async () => {
    const w=await world('idempotent');const headers={'idempotency-key':'same-intent'};
    const responses=await Promise.all([send(w.token,'POST','/api/v1/bindings',w.body,headers),send(w.token,'POST','/api/v1/bindings',w.body,headers)]);
    expect(responses.map(r=>r.statusCode)).toEqual([201,201]);expect(responses[0]!.json()).toEqual(responses[1]!.json());
    expect((await send(w.token,'GET','/api/v1/bindings')).json().total).toBe(1);
    const replay=await send(w.token,'POST','/api/v1/bindings',{...w.body,enabled:false},headers);expect(replay.statusCode).toBe(409);expect(replay.json().error.code).toBe('IDEMPOTENCY_REPLAY');
    const count=await pool.query("select count(*)::int as count from sync_changes where resource='binding'");expect(count.rows[0].count).toBe(1);
  });
  it('preserves unknown target and selector data while disabling', async () => {
    const w=await world('unknown');const binding=bindingSchema.parse((await send(w.token,'POST','/api/v1/bindings',w.body)).json());
    const targets=[{product:'future-agent',surface:'user',nativeEntry:'future-slot'}];
    await pool.query('update bindings set targets=$1::jsonb,revision_selector=$2::jsonb where id=$3', [JSON.stringify(targets),JSON.stringify({kind:'future-selector',revisionId:null}),binding.id]);
    const response=await send(w.token,'PATCH',`/api/v1/bindings/${binding.id}`,{baseGeneration:'1',enabled:false});expect(response.statusCode).toBe(200);
    expect(response.json().targets).toEqual(targets);expect(response.json().revisionSelector.kind).toBe('future-selector');expect(response.json().enabled).toBe(false);
  });
  it('conditions deletion and distinguishes tombstones from disabled records', async () => {
    const w=await world('delete');const binding=bindingSchema.parse((await send(w.token,'POST','/api/v1/bindings',w.body)).json());
    expect((await send(w.token,'DELETE',`/api/v1/bindings/${binding.id}`,undefined,{'if-match':'W/"1"'})).statusCode).toBe(400);
    expect((await send(w.token,'DELETE',`/api/v1/bindings/${binding.id}`,undefined,{'if-match':'"0"'})).statusCode).toBe(409);
    expect((await send(w.token,'DELETE',`/api/v1/bindings/${binding.id}`,undefined,{'if-match':'"1"'})).statusCode).toBe(200);
    expect((await send(w.token,'GET','/api/v1/bindings')).json().total).toBe(0);
    const page=bindingManagementPageSchema.parse((await send(w.token,'GET','/api/v1/bindings?includeDeleted=true')).json());expect(page.items[0]?.tombstonedAt).not.toBeNull();expect(page.items[0]?.binding.generation).toBe('2');
  });
  it('rejects subscriptions to deleted bindings and cannot revive terminated subscriptions', async () => {
    const w=await world('subscribe');const binding=bindingSchema.parse((await send(w.token,'POST','/api/v1/bindings',w.body)).json());
    const path=`/api/v1/devices/${w.deviceId}/subscriptions/${binding.id}`;const body={baseGeneration:'0',localInstanceIds:[w.deviceId],enabled:true,tombstone:false};
    expect((await send(w.token,'PUT',path,body)).statusCode).toBe(200);
    expect((await send(w.token,'PUT',path,{...body,baseGeneration:'1',enabled:false,tombstone:true})).statusCode).toBe(200);
    expect((await send(w.token,'PUT',path,{...body,baseGeneration:'2'})).statusCode).toBe(409);
    await send(w.token,'DELETE',`/api/v1/bindings/${binding.id}`);expect((await send(w.token,'PUT',path,{...body,baseGeneration:'2'})).statusCode).toBe(409);
    const second=bindingSchema.parse((await send(w.token,'POST','/api/v1/bindings',w.body)).json());await send(w.token,'DELETE',`/api/v1/bindings/${second.id}`);
    expect((await send(w.token,'PUT',`/api/v1/devices/${w.deviceId}/subscriptions/${second.id}`,body)).statusCode).toBe(409);
  });
});
