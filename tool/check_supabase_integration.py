"""Explicit live API smoke test. Creates disposable accounts; sends no email.
Requires an authenticated Supabase CLI and the app's .env public configuration.
Run: python3 tool/check_supabase_integration.py --run-live
All test accounts and generated hazards are deleted in finally.
"""
import json
import hashlib
import secrets
import subprocess
import sys
import uuid
from datetime import datetime, timezone
from pathlib import Path
from urllib.error import HTTPError
from urllib.request import Request, urlopen

if __name__ != '__main__' or sys.argv[1:] not in (['--run-live'], ['--run-live', '--with-photo-fixture']):
    raise SystemExit('Use --run-live to authorize disposable hosted test data.')
with_photo_fixture = '--with-photo-fixture' in sys.argv
config = dict(line.split('=', 1) for line in Path('.env').read_text().splitlines()
              if '=' in line and not line.startswith('#'))
base = config['SUPABASE_URL'].rstrip('/')
public_key = config['SUPABASE_ANON_KEY']
project_ref = base.split('//')[1].split('.')[0]
result = subprocess.run(['supabase', 'projects', 'api-keys', '--remote=' + project_ref,
                         '--reveal', '--output', 'json'], capture_output=True, text=True, check=True)
keys = json.loads(result.stdout)
admin_key = next(item['api_key'] for item in keys if item.get('name') == 'service_role')
del keys, result


def api(path, method='GET', data=None, token=None, admin=False, expected=(200, 201, 204), binary=None):
    headers = {'apikey': admin_key if admin else public_key, 'Content-Type': 'image/jpeg' if binary is not None else 'application/json'}
    if admin or token:
        headers['Authorization'] = 'Bearer ' + (admin_key if admin else token)
    req = Request(base + path, method=method, headers=headers,
                  data=binary if binary is not None else (None if data is None else json.dumps(data).encode()))
    try:
        with urlopen(req, timeout=30) as response:
            status, body = response.status, response.read()
    except HTTPError as error:
        status, body = error.code, error.read()
    # Do not print response bodies: auth responses contain tokens.
    assert status in expected, f'{method} {path.split("?")[0]}: unexpected HTTP {status}'
    return json.loads(body) if body else None


run_id = uuid.uuid4().hex
users = []
events = set()
report_keys = []
tokens = []
photo_paths = []
try:
    for i in range(3):
        email = f'ridesense-check-{run_id}-{i}@example.invalid'
        password = secrets.token_urlsafe(24)
        user = api('/auth/v1/admin/users', 'POST', {'email': email, 'password': password,
                   'email_confirm': True}, admin=True)
        users.append(user['id'])
        auth = api('/auth/v1/token?grant_type=password', 'POST', {'email': email, 'password': password})
        token = auth['access_token']
        assert auth['user']['id'] == user['id']
        api('/auth/v1/token?grant_type=password', 'POST', {'email': email, 'password': password+'wrong'}, expected=(400,))
        refreshed = api('/auth/v1/token?grant_type=refresh_token', 'POST', {'refresh_token': auth['refresh_token']})
        token = refreshed['access_token']
        tokens.append(token)
        api('/rest/v1/user_profiles', 'POST', {'uid': user['id'], 'name': 'Integration Check',
            'email': email, 'ageBand': 'Prefer not to say', 'ridingExperience': 'Prefer not to say',
            'vehicleDescription': 'Test vehicle', 'profileConsent': True}, token=token)
        profile = api('/rest/v1/user_profiles?select=uid,email', token=token)
        assert len(profile) == 1 and profile[0]['uid'] == user['id']
        if i == 0:
            # Isolated point in the ocean; refuse to merge with any existing hazard.
            assert api('/rest/v1/shared_road_events?latitude=gte.-55.24&latitude=lte.-55.23&longitude=gte.-141.00&longitude=lte.-140.97', admin=True) == [], 'Refuse to merge with existing observations'
            assert api('/rest/v1/rpc/nearby_road_events', 'POST', {'lat': -55.23456, 'lon': -140.98765}, token=token) == []
        else:
            assert api('/rest/v1/crowd_report_results?select=reportKey', token=token) == []
            assert api('/rest/v1/user_profiles?select=uid&uid=eq.'+users[0], token=token) == []
        report_key = run_id + '-' + str(i)
        report_keys.append(report_key)
        report = {'reportKey': report_key, 'ownerUid': user['id'], 'eventType': 'road_impact',
            'latitude': -55.23456, 'longitude': -140.98765, 'horizontalAccuracyM': 5,
            'observedAtUtc': datetime.now(timezone.utc).isoformat(), 'source': 'manual',
            'evidenceKind': 'integration_test', 'evidenceConfidence': 1,
            'driverConfirmed': True, 'locationShareConsented': True}
        if with_photo_fixture and i == 0:
            photo_paths.append(user['id'] + '/' + report_key + '/fixture.jpg')
            report['evidence'] = {'photoShareConsented': True, 'photos': [{'path': photo_paths[0], 'phase': 'before'}]}
        if with_photo_fixture and i == 1:
            api('/storage/v1/object/sign/community-evidence/' + photo_paths[0], 'POST', {'expiresIn': 60}, token=token, expected=(400,403,404))
        api('/rest/v1/rpc/submit_crowd_report', 'POST', {'report': report}, token=token)
        # Track result before assertions/retry so cleanup runs even if subsequent checks fail.
        outcome = api('/rest/v1/crowd_report_results?reportKey=eq.'+report_key, token=token)[0]
        events.add(outcome['sharedEventId'])
        if with_photo_fixture and i == 0:
            # Synthetic JPEG marker bytes, never a file from the user's camera.
            api('/storage/v1/object/community-evidence/' + photo_paths[0], 'POST', token=token, binary=bytes([255,216,255,217]))
        if with_photo_fixture and i == 1:
            signed = api('/storage/v1/object/sign/community-evidence/' + photo_paths[0], 'POST', {'expiresIn': 60}, token=token)
            assert signed.get('signedURL'), 'Verified photo must support authorized signed access'
            assert api('/rest/v1/rpc/community_evidence', 'POST', {'target': outcome['sharedEventId']}, token=token)

        api('/rest/v1/rpc/submit_crowd_report', 'POST', {'report': report}, token=token)
        assert outcome['verificationStatus'] == ['candidate', 'verified', 'verified'][i]
        nearby = api('/rest/v1/rpc/nearby_road_events', 'POST', {'lat': -55.23456, 'lon': -140.98765}, token=token)
        if i == 0:
            assert nearby == [], 'Single-contributor candidate must stay private'
            assert api('/rest/v1/shared_road_events?id=eq.'+outcome['sharedEventId'], token=token) == []
        else:
            assert len(nearby) == 1 and nearby[0]['reportCount'] == i+1
            assert nearby[0]['independentDriverCount'] == i+1
        api('/rest/v1/shared_road_events?id=eq.'+outcome['sharedEventId'], 'PATCH', {'status': 'verified'}, token=token, expected=(403,))
        print(f'Account {i+1}: sign-in, refresh, profile, privacy, upload/retry and {outcome["verificationStatus"]} passed.')
    if with_photo_fixture:
        fixture=bytes([255,216,255,217])
        late={'report_key':report_keys[0], 'consented':True, 'photos':[
            {'id':99,'phase':'after','capturedAt':datetime.now(timezone.utc).isoformat(),
             'sha256':hashlib.sha256(fixture).hexdigest()}]}
        api('/rest/v1/rpc/attach_crowd_photos','POST',{**late,'consented':False},token=tokens[0],expected=(400,))
        api('/rest/v1/rpc/attach_crowd_photos','POST',late,token=tokens[1],expected=(400,))
        api('/rest/v1/rpc/attach_crowd_photos','POST',late,token=tokens[0])
        api('/rest/v1/rpc/attach_crowd_photos','POST',late,token=tokens[0])
        photo_paths.append(users[0]+'/'+report_keys[0]+'/99.jpg')
        api('/storage/v1/object/community-evidence/'+photo_paths[-1],'POST',token=tokens[0],binary=fixture)
        assert api('/storage/v1/object/sign/community-evidence/'+photo_paths[-1],'POST',{'expiresIn':60},token=tokens[1]).get('signedURL')
        print('Late attachment: explicit consent, ownership, idempotent registration and verified photo access passed.')
    statuses = api('/rest/v1/rpc/community_report_statuses_page', 'POST',
                   {'after_key': None, 'page_size': 50}, token=tokens[0])
    assert statuses[0]['verificationStatus'] == 'verified', 'First contributor must see updated status'
    for i in [1, 2]:
        api('/rest/v1/rpc/withdraw_crowd_report', 'POST', {'report_key': report_keys[i]}, token=tokens[i])
    assert api('/rest/v1/rpc/nearby_road_events', 'POST', {'lat': -55.23456, 'lon': -140.98765}, token=tokens[0]) == []
    if with_photo_fixture:
        api('/storage/v1/object/sign/community-evidence/' + photo_paths[0], 'POST', {'expiresIn': 60}, token=tokens[1], expected=(400,403,404))
        print('Synthetic photo: private candidate access denied, verified access allowed, withdrawal revokes new access.')
    print('Updated contributor status and removal below the two-account threshold passed.')
    api('/rest/v1/user_profiles?select=uid', expected=(401,))
    print('Anonymous access denied as expected.')
finally:
    failures = []
    # Discover any event created if a response was lost before its ID was recorded.
    for report_key in report_keys:
        try:
            rows = api('/rest/v1/crowd_report_results?reportKey=eq.'+report_key, admin=True)
            events.update(row['sharedEventId'] for row in rows if row.get('sharedEventId'))
        except Exception:
            failures.append('result lookup '+report_key)
    if photo_paths:
        try:
            api('/storage/v1/object/community-evidence', 'DELETE', {'prefixes': photo_paths}, admin=True)
        except Exception:
            failures.append('synthetic photo cleanup')
    for user_id in users:
        try:
            api('/auth/v1/admin/users/'+user_id, 'DELETE', admin=True)
        except Exception:
            failures.append('account '+user_id)
    for event_id in events:
        try:
            api('/rest/v1/shared_road_events?id=eq.'+event_id, 'DELETE', admin=True)
        except Exception:
            failures.append('event '+event_id)
    if failures:
        raise RuntimeError('Cleanup needs attention: '+', '.join(failures))
    print('Temporary accounts, profiles, reports, results, hazards and any synthetic photo removed; no email sent.')
