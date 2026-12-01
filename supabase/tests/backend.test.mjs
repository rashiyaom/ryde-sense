// Run: npm install --prefix /tmp/ryde-db-test @electric-sql/pglite
// PGLITE_MODULE=/tmp/ryde-db-test/node_modules/@electric-sql/pglite/dist/index.js node --test supabase/tests/backend.test.mjs
import {readFile} from 'node:fs/promises';
import {test} from 'node:test';
import assert from 'node:assert/strict';
const {PGlite} = await import(process.env.PGLITE_MODULE || '@electric-sql/pglite');

test('schema, report validation, corroboration, idempotency and RLS', async () => {
  const db = new PGlite();
  try {
    await db.exec(`
      create role anon; create role authenticated;
      create schema auth;
      create table auth.users(id uuid primary key);
      create function auth.uid() returns uuid language sql stable as
        $$select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid$$;
      create function auth.jwt() returns jsonb language sql stable as
        $$select jsonb_build_object('email',current_setting('request.jwt.claim.email',true))$$;
      grant usage on schema auth, public to authenticated, anon;
      grant execute on all functions in schema auth to authenticated, anon;
      insert into auth.users values
        ('00000000-0000-0000-0000-000000000001'),
        ('00000000-0000-0000-0000-000000000002'),
        ('00000000-0000-0000-0000-000000000003');
    `);
    await db.exec(await readFile(new URL('../migrations/202611290001_initial.sql', import.meta.url), 'utf8'));
    const uid = n => `00000000-0000-0000-0000-00000000000${n}`;
    const login = async n => {
      await db.exec('reset role; set role authenticated');
      await db.query("select set_config('request.jwt.claim.sub',$1,false), set_config('request.jwt.claim.email',$2,false)", [uid(n), `rider${n}@example.com`]);
    };
    const report = (key, n = 1, changes = {}) => ({reportKey:key, ownerUid:uid(n), eventType:'road_impact', latitude:12.97, longitude:77.59,
      horizontalAccuracyM:5, observedAtUtc:new Date().toISOString(), source:'manual', evidenceKind:'driver',
      driverConfirmed:true, locationShareConsented:true, ...changes});
    const submit = payload => db.query('select public.submit_crowd_report($1::jsonb)', [JSON.stringify(payload)]);
    const results = () => db.query('select * from public.crowd_report_results');
    await login(1);
    await db.query(`insert into public.user_profiles (uid,name,email,"ageBand","ridingExperience","vehicleDescription","profileConsent")
      values ($1,'Rider One','rider1@example.com','25–34','1–3 years','Motorcycle',true)`, [uid(1)]);
    const first = report('first');
    await submit(first);
    await submit(first);
    let shared = await db.query('select * from public.nearby_road_events(12.97,77.59)');
    assert.equal(shared.rows[0].reportCount, 1, 'retry is idempotent');
    assert.equal(shared.rows[0].status, 'candidate');
    await assert.rejects(submit({...first, latitude:13}), /immutable/);
    await assert.rejects(submit(report('forged',2)), /owner/);
    await assert.rejects(db.query("update public.shared_road_events set status='verified'"), /permission denied/);
    await assert.rejects(db.query('select * from public.event_contributors'), /permission denied/);
    await submit(report('same-driver'));
    shared = await db.query('select * from public.shared_road_events');
    assert.equal(shared.rows[0].independentDriverCount, 1);
    assert.equal(shared.rows[0].reportCount, 2);
    for (const [key, changes, reason] of [
      ['bad-gps',{horizontalAccuracyM:16},'invalid_gps_accuracy'],
      ['no-consent',{locationShareConsented:false},'missing_confirmation_or_consent'],
      ['no-location',{latitude:null},'invalid_location'],
      ['bad-confidence',{evidenceConfidence:2},'invalid_confidence'],
      ['stale',{observedAtUtc:'2000-01-01T00:00:00Z'},'stale_report'],
      ['future',{observedAtUtc:'2999-01-01T00:00:00Z'},'invalid_observation_time'],
    ]) {
      await submit(report(key,1,changes));
      const row = await db.query('select * from public.crowd_report_results where "reportKey"=$1',[key]);
      assert.equal(row.rows[0].reasonCode,reason);
    }
    await login(2);
    assert.equal((await results()).rows.length,0,'other reports remain private');
    assert.equal((await db.query('select * from public.user_profiles')).rows.length,0,'other profiles remain private');
    await assert.rejects(db.query(`insert into public.user_profiles (uid,name,email,"ageBand","ridingExperience","vehicleDescription","profileConsent")
      values ($1,'Imposter','rider2@example.com','25–34','1–3 years','Motorcycle',true)`, [uid(1)]), /row-level security/);
    await submit(report('second-driver',2));
    shared = await db.query('select * from public.shared_road_events');
    assert.equal(shared.rows[0].status,'corroborated');
    await login(3);
    await submit(report('third-driver',3));
    shared = await db.query('select * from public.shared_road_events');
    assert.equal(shared.rows[0].status,'verified');
    assert.equal(shared.rows[0].independentDriverCount,3);
    assert.equal((await db.query('select * from public.nearby_road_events(0,0)')).rows.length,0);
    await db.exec("reset role; set role anon; select set_config('request.jwt.claim.sub','',false)");
    await assert.rejects(submit(report('anonymous')), /permission denied/);
    await assert.rejects(db.query('select * from public.user_profiles'), /permission denied/);
  } finally { await db.close(); }
});
