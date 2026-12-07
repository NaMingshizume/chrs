"""Minimal CHRS diagnostics/evidence. No model calls or database mutations."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import queue
import shutil
import subprocess
import threading
import tomllib

def loader(cli, home):
    env = dict(os.environ, CODEX_HOME=str(home))
    proc = subprocess.Popen([str(cli), 'app-server', '--stdio'], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, encoding='utf-8', env=env)
    messages = queue.Queue()
    def read():
        for line in proc.stdout:
            try: messages.put(json.loads(line))
            except ValueError: pass
    threading.Thread(target=read, daemon=True).start()
    def send(value):
        proc.stdin.write(json.dumps(value)+'\n'); proc.stdin.flush()
    def request(i, method, params):
        send({'jsonrpc':'2.0','id':i,'method':method,'params':params})
        # Bound the entire request, including unrelated notifications.
        import time
        deadline=time.monotonic()+20
        while True:
            remaining=deadline-time.monotonic()
            if remaining<=0: raise TimeoutError('Native loader timeout')
            value=messages.get(timeout=remaining)
            if value.get('id')==i:
                if 'error' in value: raise RuntimeError('Native loader returned an error')
                return value.get('result',{})
    try:
        request(1,'initialize',{'clientInfo':{'name':'chrs_health','version':'0.6.1'},'capabilities':{'experimentalApi':True}})
        send({'jsonrpc':'2.0','method':'initialized'})
        catalog=request(2,'plugin/list',{'marketplaceKinds':['local'],'forceRefetch':False})
        entries=[{'marketplace':m.get('name'),'marketplace_path':m.get('path'),'name':p.get('name'),'installed':p.get('installed'),'enabled':p.get('enabled')} for m in catalog.get('marketplaces',[]) if m.get('name')=='chihaku-local' for p in m.get('plugins',[]) if p.get('name')=='chrs']
        result=request(3,'skills/list',{'cwds':[str(Path.cwd())],'forceReload':True})
        skills=[{'name':s['name'],'path':s.get('path'),'enabled':s.get('enabled')} for d in result.get('data',[]) for s in d.get('skills',[]) if s.get('pluginId')=='chrs@chihaku-local' and s.get('name')=='chrs:chrs']
        return {'catalog':entries,'skills':skills}
    finally:
        proc.terminate()
        try: proc.wait(timeout=5)
        except subprocess.TimeoutExpired: proc.kill(); proc.wait()

def doctor(args):
    home=Path(os.environ.get('CODEX_HOME',str(Path.home()/'.codex')))
    result={'checks':{},'model_calls':0,'project_initialized':(Path(args.root)/'chrs.json').exists()}
    checks=result['checks']
    config=tomllib.loads((home/'config.toml').read_text(encoding='utf-8-sig'))
    checks['enabled']=config.get('plugins',{}).get('chrs@chihaku-local',{}).get('enabled') is True
    source=Path(config.get('marketplaces',{}).get('chihaku-local',{}).get('source','__missing__'))
    package=source/'plugins/chrs'
    personal=home.parent/'.agents/plugins/marketplace.json'
    # A CLI-registered marketplace needs no duplicate personal registry entry.
    result['legacy_personal_marketplace_match']=False
    if personal.is_file():
        try:
            market=json.loads(personal.read_text(encoding='utf-8-sig'))
            result['legacy_personal_marketplace_match']=market.get('name')=='chihaku-local' and any(p.get('name')=='chrs' and p.get('source',{}).get('source')=='local' and (personal.parent.parent.parent/p['source'].get('path','__missing__')).resolve()==package.resolve() for p in market.get('plugins',[]))
        except (OSError, ValueError, AttributeError):
            result['legacy_personal_marketplace_match']=None
    checks['source_exists']=(package/'.codex-plugin/plugin.json').is_file()
    if checks['source_exists']:
        manifest=json.loads((package/'.codex-plugin/plugin.json').read_text(encoding='utf-8-sig'))
        version=manifest['version'];result['version']=version
        cache=home/'plugins/cache/chihaku-local/chrs'/version
        files=[p for p in package.rglob('*') if p.is_file()]
        checks['cache_matches_source']=bool(files) and all((cache/p.relative_to(package)).is_file() and hashlib.sha256(p.read_bytes()).digest()==hashlib.sha256((cache/p.relative_to(package)).read_bytes()).digest() for p in files)
        checks['no_extra_cache_files']=cache.exists() and {p.relative_to(cache) for p in cache.rglob('*') if p.is_file()}=={p.relative_to(package) for p in files}
    choices=list((Path(os.environ.get('LOCALAPPDATA',''))/'OpenAI/Codex/bin').glob('*/codex.exe'))
    from_path = shutil.which('codex.exe') or shutil.which('codex')
    cli=Path(args.cli) if args.cli else (max(choices,key=lambda p:p.stat().st_mtime) if choices else (Path(from_path) if from_path else None))
    if args.skip_loader or cli is None:
        checks['native_catalog']=None
        checks['native_loader']=None
    else:
        loaded=loader(cli,home);skills=loaded['skills'];result['native_skills']=skills
        result['native_catalog']=loaded['catalog']
        checks['native_catalog']=any(p['installed'] is True and p['enabled'] is True for p in loaded['catalog'])
        result['loader_mode']='default'
        checks['native_loader']=any(s['enabled'] is True and s['path'] and (not checks.get('source_exists') or Path(s['path']).resolve()==(cache/'skills/chrs/SKILL.md').resolve()) for s in skills)
    result['status']='FAIL' if False in checks.values() else ('UNVERIFIED' if None in checks.values() else 'PASS')
    return result

def evidence(paths):
    sessions=[]
    for name in paths:
        path=Path(name); metadata=None; turns=[]; completions=[]
        with path.open(encoding='utf-8-sig') as stream:
            for line in stream:
                row=json.loads(line);payload=row.get('payload',{})
                if row.get('type')=='session_meta':
                    metadata={k:payload.get(k) for k in ('id','timestamp','cwd','source')}
                elif row.get('type')=='turn_context':
                    turns.append({k:payload.get(k) for k in ('turn_id','model','effort')})
                elif row.get('type')=='event_msg' and payload.get('type')=='task_complete':
                    completions.append({k:payload.get(k) for k in ('turn_id','duration_ms')})
        sessions.append({'session_id':metadata.get('id') if metadata else None,'source':metadata.get('source') if metadata else None,'turns':turns,'completions':completions,'model_metadata_present':bool(turns) and all(t.get('model') for t in turns)})
    return {'status':'EXTRACTED','sessions':sessions,'attribution':'Match session/turn and parent-child IDs to the batch; these local files are not signed proof.'}

def main():
    p=argparse.ArgumentParser();sub=p.add_subparsers(dest='action',required=True)
    d=sub.add_parser('doctor');d.add_argument('--root',default=str(Path.cwd()));d.add_argument('--cli');d.add_argument('--skip-loader',action='store_true')
    e=sub.add_parser('evidence');e.add_argument('--session',action='append',required=True)
    args=p.parse_args()
    try: result=doctor(args) if args.action=='doctor' else evidence(args.session)
    except Exception as error: result={'status':'ERROR','error_type':type(error).__name__,'message':str(error)}
    print(json.dumps(result,indent=2))
    return 1 if result['status'] in ('ERROR','FAIL') else 0
if __name__=='__main__': raise SystemExit(main())
