"""CHRS capability-aware plan builder. Planning only; never launches agents."""
from __future__ import annotations
import argparse, hashlib, json, os, re, subprocess, sys, threading, queue, time
from datetime import datetime, timezone, timedelta
from pathlib import Path, PureWindowsPath

PROFILES = {
 "gpt-6-luna": {"kinds": {"implementation","debug","testing","extraction"}, "complexities":{"simple","moderate"}, "preference":0},
 "gpt-6.1-terra": {"kinds": {"analysis","review","research"}, "complexities":{"simple","moderate"}, "preference":1},
 "gpt-6.1-sol": {"kinds": {"implementation","debug","testing","extraction","analysis","review","research"}, "complexities":{"simple","moderate","complex"}, "preference":2},
}
KINDS=set().union(*(x["kinds"] for x in PROFILES.values()))
EFFORTS=["low","medium","high","xhigh"]
SAFE=re.compile(r"^[A-Za-z0-9][A-Za-z0-9_.-]{0,79}$")

class RouteError(ValueError): pass

def _err(s): raise RouteError(s)
def _utcnow(): return datetime.now(timezone.utc)
def _parse_time(s):
 try:
  d=datetime.fromisoformat(s.replace("Z","+00:00"))
  if d.tzinfo is None: _err("catalog timestamp must include timezone")
  return d.astimezone(timezone.utc)
 except (ValueError,AttributeError): _err("malformed catalog timestamp")
def _root(root): return Path(root).resolve()
def _plugin_path(p):
 p=Path(p).resolve()
 try:
  p.relative_to((Path.home()/".codex"/"plugins").resolve()); return True
 except ValueError: pass
 parts=tuple(x.lower() for x in p.parts)
 package_root=p.name.lower()=="chrs" and (p/"skills"/"chrs").is_dir()
 plugin_root=(p/"chrs"/"skills"/"chrs").is_dir()
 return package_root or plugin_root or any(parts[i:i+3]==("chrs","skills","chrs") for i in range(max(0,len(parts)-2))) or (len(parts)>=2 and parts[-2:]==("skills","chrs"))
def _project_path(root, rel):
 if not isinstance(rel,str) or not rel or rel=="none" or PureWindowsPath(rel).is_absolute() or Path(rel).is_absolute() or re.match(r"^[A-Za-z]:",rel) or rel.startswith(("\\\\","//")): _err("write paths must be project-relative")
 parts=rel.replace("\\","/").split("/")
 if any(x in ("",".","..") or ":" in x for x in parts): _err("unsafe project-relative path")
 p=(root/Path(*parts)).resolve()
 if p!=root and root not in p.parents: _err("path escapes project root")
 if _plugin_path(p): _err("project root or path is inside plugin storage")
 return p
def _load_json(path, default):
 try: return json.loads(path.read_text(encoding="utf-8-sig"))
 except FileNotFoundError: return default
 except Exception: _err("malformed JSON: "+str(path.name))
def _state(root):
 d={"work_mode":"AUTO","mode":"AUTO","max_luna_agents":3,"delegation_strategy":"adaptive","max_helper_calls":6,"smart_routing":True,"model_allowlist":[],"model_denylist":[],"new_model_policy":"candidate"}
 v=_load_json(root/"chrs.json",{})
 if not isinstance(v,dict): _err("malformed CHRS state")
 d.update(v)
 if d["work_mode"] not in ("AUTO","A","B","C") or d["mode"] not in ("AUTO","CONFIRM"): _err("invalid CHRS mode state")
 if d["delegation_strategy"] not in ("direct","adaptive"): _err("invalid delegation strategy")
 for key,low,high in (("max_luna_agents",0,3),("max_helper_calls",0,30)):
  value=d[key]
  if type(value) is not int or not low<=value<=high: _err("invalid CHRS budget: "+key)
 if type(d["smart_routing"]) is not bool: _err("smart_routing must be boolean")
 for key in ("model_allowlist","model_denylist"):
  if not isinstance(d[key],list) or any(not isinstance(x,str) or not x for x in d[key]) or len(set(d[key]))!=len(d[key]): _err("invalid model id list: "+key)
 if d["new_model_policy"]!="candidate": _err("unsupported new_model_policy")
 return d
def _profiles(root):
 prof={k:{"status":"eligible","kinds":sorted(v["kinds"]),"complexities":sorted(v["complexities"]),"preference":v["preference"],"evidence":"bundled configurable baseline; not measured aptitude or quota"} for k,v in PROFILES.items()}
 p=_load_json(root/".chrs"/"model-profiles.json",{})
 if not isinstance(p,dict): _err("malformed model profiles")
 rows=p.get("models",p)
 if isinstance(rows,list): rows={x.get("id"):x for x in rows if isinstance(x,dict)}
 if not isinstance(rows,dict): _err("malformed model profiles")
 for mid,x in rows.items():
  if not isinstance(mid,str) or not isinstance(x,dict): _err("malformed model profile")
  if mid in prof: base=prof[mid].copy(); base.update(x); prof[mid]=base
  else: prof[mid]=dict(x)
  y=prof[mid]
  if y.get("status") not in ("eligible","candidate") or not isinstance(y.get("kinds"),list) or any(k not in KINDS for k in y["kinds"]) or not isinstance(y.get("complexities"),list) or any(c not in ("simple","moderate","complex") for c in y["complexities"]) or not isinstance(y.get("preference"),int) or (not isinstance(y.get("evidence"),str) or not y["evidence"].strip()):
   _err("invalid profile fields for "+mid)
 return prof
def _catalog(root,catalog=None):
 c=catalog if catalog is not None else _load_json(root/".chrs"/"model-catalog.json",None)
 if not isinstance(c,dict) or not isinstance(c.get("models"),list): _err("missing or malformed model catalog; refresh it first")
 stamp=c.get("generated_utc"); t=_parse_time(stamp); now=_utcnow()
 if t>now+timedelta(minutes=5): _err("catalog timestamp is in the future")
 if now-t>timedelta(minutes=60): _err("model catalog is stale; refresh it first")
 models={}
 for m in c["models"]:
  if not isinstance(m,dict) or not isinstance(m.get("id"),str) or not isinstance(m.get("efforts"),list): _err("malformed catalog model")
  if m["id"] in models or any(e not in EFFORTS+ ["max","ultra"] for e in m["efforts"]): _err("malformed/duplicate catalog model")
  models[m["id"]]=set(m["efforts"])
 return c,models

def _digest(plan):
 x={k:v for k,v in plan.items() if k!="plan_digest"}
 return hashlib.sha256(json.dumps(x,sort_keys=True,separators=(",",":"),ensure_ascii=False).encode()).hexdigest()
def _check_request(r):
 if not isinstance(r,dict) or not SAFE.fullmatch(str(r.get("task_id",""))) or not isinstance(r.get("task"),str) or not r["task"].strip(): _err("request needs safe task_id and nonempty task")
 comp=r.get("complexity","moderate")
 if comp not in ("simple","moderate","complex"): _err("unsupported overall complexity")
 if "need_independent_review" in r and type(r["need_independent_review"]) is not bool: _err("need_independent_review must be boolean")
 if "work_mode" in r and r["work_mode"] not in ("AUTO","A","B","C"): _err("invalid requested work mode")
 rows=r.get("subtasks",[])
 if not isinstance(rows,list): _err("subtasks must be a list")
 seen=set(); gates_complete=True
 for s in rows:
  if not isinstance(s,dict) or not SAFE.fullmatch(str(s.get("id",""))) or s["id"] in seen: _err("invalid/duplicate subtask id")
  seen.add(s["id"])
  if s.get("role") not in ("Luna","Terra") or s.get("kind") not in KINDS or s.get("complexity") not in ("simple","moderate","complex"): _err("unsupported subtask role, kind, or complexity")
  if "model" in s and not isinstance(s["model"],str): _err("explicit model must be a string id")
  if "effort" in s and not isinstance(s["effort"],str): _err("explicit effort must be a string")
  if not isinstance(s.get("task"),str) or not s["task"].strip(): _err("subtask task must be a nonempty string")
  for f in ("inputs","outputs","acceptance","independence","benefit"):
   if not isinstance(s.get(f),str) or not s[f].strip(): gates_complete=False
  files=s.get("files_to_write")
  if not isinstance(files,list) or not files or any(not isinstance(x,str) for x in files): _err("files_to_write must be a nonempty list")
  if "none" in files and files!=["none"]: _err("files_to_write ['none'] cannot be mixed with paths")
  if any(x!="none" and (not x or PureWindowsPath(x).is_absolute() or Path(x).is_absolute() or re.match(r"^[A-Za-z]:",x) or any(part in ("..","") or ":" in part for part in x.replace("\\","/").split("/"))) for x in files): _err("unsafe files_to_write")
  deps=s.get("depends_on",[])
  if not isinstance(deps,list) or any(x not in seen and x not in [z.get("id") for z in rows] for x in deps): _err("unknown dependency")
  if s.get("role")=="Terra" and files != ["none"]: _err("Terra reviewer must have files_to_write ['none']")
 ids={s["id"] for s in rows}
 for s in rows:
  if any(d not in ids or d==s["id"] for d in s.get("depends_on",[])): _err("unknown/self dependency")
 # DAG
 by={s["id"]:s for s in rows}; visiting=set(); done=set()
 def visit(i):
  if i in visiting: _err("cyclic dependency graph")
  if i in done:return
  visiting.add(i)
  for d in by[i].get("depends_on",[]):visit(d)
  visiting.remove(i);done.add(i)
 for i in ids:visit(i)
 return comp,rows,by,gates_complete

def _overlap(a,b):
 if "none" in a or "none" in b:return False
 for x in a:
  for y in b:
   px=Path(x); py=Path(y)
   if px==py or px in py.parents or py in px.parents:return True
 return False

def build_plan(root,request,catalog):
 root=_root(root)
 if _plugin_path(root): _err("project root is inside plugin storage")
 comp,subs,by,gates_complete=_check_request(request); state=_state(root); c,available=_catalog(root,catalog); profiles=_profiles(root)
 if not state.get("smart_routing",True): _err("smart routing disabled")
 mode=request.get("work_mode",state.get("work_mode","AUTO"))
 if mode not in ("AUTO","A","B","C"): _err("invalid work mode")
 if mode in ("B","C") and (state["delegation_strategy"]=="direct" or state["max_luna_agents"]==0 or state["max_helper_calls"]==0): _err("explicit delegation blocked by current policy")
 if state.get("work_mode")=="A":
  if mode in ("B","C"): _err("CHRS work_mode A prohibits delegation")
  mode="A"
 if mode in ("B","C") and not gates_complete: _err("explicit delegation requires complete nonempty gates")
 if request.get("need_independent_review",False) and not any(s.get("role")=="Terra" for s in subs): _err("independent review requested without reviewer")
 if request.get("need_independent_review",False) and not gates_complete: _err("independent review requires complete nonempty gates")
 if not subs: chosen="A"
 elif mode=="AUTO":
  if not gates_complete or (comp=="simple" and not request.get("need_independent_review",False)): chosen="A"
  elif state.get("delegation_strategy")=="direct" or state["max_helper_calls"]==0 or state["max_luna_agents"]==0: chosen="A"
  else:
   n=sum(s["role"]=="Luna" for s in subs); t=sum(s["role"]=="Terra" for s in subs)
   chosen="C" if n in (1,2) and t==1 else "B" if n==1 and t==0 else "A"
 else: chosen=mode
 if chosen=="A":
  if mode in ("B","C"): _err("explicit delegation mode has no usable worker plan")
  return _finish(request,[],"A","AUTO selected direct execution",c,state)
 if len(subs)>3 or len(subs)>int(state.get("max_luna_agents",3)): _err("worker cap exceeded")
 if len(subs)>int(state.get("max_helper_calls",6)): _err("helper-call budget exceeded")
 if chosen=="B" and (len(subs)!=1 or any(s["role"]!="Luna" for s in subs)): _err("B requires exactly one Luna worker")
 if chosen=="C" and not (1<=sum(s["role"]=="Luna" for s in subs)<=2 and sum(s["role"]=="Terra" for s in subs)==1): _err("C requires one or two Luna workers and one Terra reviewer")
 for s in subs:
  if s["role"]=="Terra":
   executors=[x["id"] for x in subs if x["role"]=="Luna"]
   if s["kind"]=="review" and not set(executors).issubset(s.get("depends_on",[])): _err("review worker must depend on every executor")
 # overlapping writes must have transitive ordering
 def ancestors(i):
  out=set()
  for d in by[i].get("depends_on",[]):out.add(d);out|=ancestors(d)
  return out
 for i,a in enumerate(subs):
  for b in subs[i+1:]:
   if _overlap(a["files_to_write"],b["files_to_write"]) and a["id"] not in ancestors(b["id"]) and b["id"] not in ancestors(a["id"]): _err("unordered workers have overlapping write scopes")
 deny=set(state.get("model_denylist",[])); allow=set(state.get("model_allowlist",[]))
 workers=[]
 for s in subs:
  kind=s["kind"]; complexity=s["complexity"]
  explicit=s.get("model"); effort=s.get("effort")
  if effort and effort not in EFFORTS: _err("explicit max/ultra or invalid effort is not allowed")
  candidates=[]
  ids=[explicit] if explicit else sorted(profiles,key=lambda x:(profiles[x].get("preference",999),x))
  for mid in ids:
   p=profiles.get(mid)
   if explicit:
    if mid not in available or mid in deny or (allow and mid not in allow): _err("explicit model is unavailable or disallowed")
    candidates.append((mid,p or {}))
    continue
   if not p or mid not in available or mid in deny or (allow and mid not in allow):continue
   if p.get("status")!="eligible" or kind not in p.get("kinds",[]) or complexity not in p.get("complexities",[]):continue
   candidates.append((mid,p))
  target=effort or {"simple":"low","moderate":"medium","complex":"high"}[complexity]
  selected=None
  for mid,p in candidates:
   supported=available[mid]
   valid=[e for e in EFFORTS if e in supported]
   if effort:
    if target not in supported: _err("explicit effort unsupported by selected model")
    chosen_effort=target
   else:
    ix=EFFORTS.index(target); stronger=[e for e in EFFORTS[ix:] if e in valid]
    if not stronger: continue
    chosen_effort=stronger[0]
   selected=(mid,p,chosen_effort);break
  if selected is None: _err("no eligible available model with supported effort for "+s["id"])
  mid,p,requested=selected
  workers.append({"id":s["id"],"role":s["role"],"model":mid,"reasoning_effort":requested,"task":s["task"],"kind":kind,"files_to_write":s["files_to_write"],"depends_on":s.get("depends_on",[]),"inputs":s["inputs"],"outputs":s["outputs"],"acceptance":s["acceptance"],"reason":"explicit user model override" if explicit else "lowest-preference eligible profile matching capability"})
 return _finish(request,workers,chosen,"delegation fits requested worker roles and gates",c,state)

def _finish(request,workers,mode,reason,c,state):
 workers=sorted(workers,key=lambda w:w["role"]=="Terra")
 by={w["id"]:w for w in workers}; remaining=set(by); waves=[]; done=set()
 while remaining:
  wave=sorted(i for i in remaining if set(by[i]["depends_on"]).issubset(done))
  if not wave:_err("cyclic worker dependency graph")
  waves.append(wave);done.update(wave);remaining.difference_update(wave)
 plan={"schema_version":"0.5","task_id":request["task_id"],"work_mode":mode,"reason":reason,"request":request,"workers":workers,"waves":waves,"catalog_generated_utc":c["generated_utc"],"policy":{"max_luna_agents":state.get("max_luna_agents",3),"max_helper_calls":state.get("max_helper_calls",6),"delegation_strategy":state.get("delegation_strategy","adaptive"),"model_allowlist":state.get("model_allowlist",[]),"model_denylist":state.get("model_denylist",[])},"actual_agents_launched":0}
 plan["plan_digest"]=_digest(plan);return plan

def validate_plan(root,plan):
 plan_keys={"schema_version","task_id","work_mode","reason","request","workers","waves","catalog_generated_utc","policy","actual_agents_launched","plan_digest"}
 worker_keys={"id","role","model","reasoning_effort","task","kind","files_to_write","depends_on","inputs","outputs","acceptance","reason"}
 if not isinstance(plan,dict) or set(plan)!=plan_keys or plan.get("schema_version")!="0.5" or plan.get("plan_digest")!=_digest(plan): _err("plan schema/digest invalid or tampered")
 if not isinstance(plan.get("policy"),dict) or not isinstance(plan.get("reason"),str) or not isinstance(plan.get("task_id"),str): _err("malformed plan metadata")
 rebuilt=build_plan(root,plan.get("request",{}),_load_json(_root(root)/".chrs"/"model-catalog.json",None))
 # Validate constraints and live capabilities, while preserving snapshot model choices.
 cat,avail=_catalog(_root(root)); state=_state(_root(root)); prof=_profiles(_root(root)); workers=plan.get("workers")
 if not isinstance(workers,list) or len(workers)>3 or type(plan.get("actual_agents_launched")) is not int or plan.get("actual_agents_launched")!=0: _err("invalid worker count or execution claim")
 if plan.get("work_mode")!=rebuilt.get("work_mode") or len(workers)!=len(rebuilt["workers"]): _err("plan no longer meets current routing restrictions")
 if any(not isinstance(w,dict) or set(w)!=worker_keys for w in workers): _err("malformed worker record")
 if any(not isinstance(w.get("id"),str) for w in workers) or len({w["id"] for w in workers})!=len(workers) or {w["id"] for w in workers}!={w["id"] for w in rebuilt["workers"]}: _err("worker ids do not match request")
 if plan.get("task_id")!=plan.get("request",{}).get("task_id"): _err("plan task id differs from request")
 allow=set(state.get("model_allowlist",[])); deny=set(state.get("model_denylist",[]))
 for w in workers:
  if not isinstance(w,dict) or w.get("model") not in avail or w["model"] in deny or (allow and w["model"] not in allow):_err("planned model currently unavailable or disallowed")
  if w.get("reasoning_effort") not in EFFORTS or w.get("reasoning_effort") not in avail[w["model"]]:_err("planned effort no longer supported or is forbidden")
  p=prof.get(w["model"],{})
  sub=next((x for x in plan["request"].get("subtasks",[]) if x.get("id")==w.get("id")),None)
  if not sub:_err("worker does not map to a request subtask")
  for field in ("role","task","kind","files_to_write","depends_on","inputs","outputs","acceptance"):
   if w.get(field)!=sub.get(field,[] if field in ("files_to_write","depends_on") else None):_err("worker content differs from request: "+field)
  is_override=sub.get("model") is not None
  expected_effort=sub.get("effort")
  if expected_effort is not None and w.get("reasoning_effort")!=expected_effort:_err("worker effort differs from explicit request")
  if expected_effort is None:
   minimum={"simple":0,"moderate":1,"complex":2}[sub["complexity"]]
   if EFFORTS.index(w["reasoning_effort"])<minimum:_err("worker effort is too low for requested complexity")
  if is_override:
   if sub["model"]!=w.get("model") or w.get("reason")!="explicit user model override":_err("invalid explicit model override")
  elif p.get("status")!="eligible" or w.get("kind") not in p.get("kinds",[]) or sub["complexity"] not in p.get("complexities",[]) or w.get("kind") not in KINDS:_err("planned profile no longer eligible")
 # Recompute dependency waves to detect malformed snapshots.
 expected=[]; done=set(); pending={w["id"]:set(w.get("depends_on",[])) for w in workers}
 while pending:
  wave=sorted(i for i,deps in pending.items() if deps.issubset(done))
  if not wave:_err("invalid worker dependency graph")
  expected.append(wave);done.update(wave)
  for i in wave:pending.pop(i)
 if plan.get("waves")!=expected:_err("worker waves do not match dependencies")
 return plan

def refresh_catalog(root,cli):
 root=_root(root)
 if _plugin_path(root):_err("project root is inside plugin storage")
 # Bounded JSON-RPC over the official local app-server; this does not invoke a model.
 proc=subprocess.Popen([str(cli),"app-server","--stdio"],stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,text=True,encoding="utf-8",env=os.environ.copy())
 messages=queue.Queue()
 def reader():
  try:
   for line in proc.stdout:
    try: messages.put(json.loads(line))
    except ValueError: continue
  finally: messages.put(None)
 threading.Thread(target=reader,daemon=True).start()
 def send(obj):
  if proc.poll() is not None:_err("app-server exited")
  proc.stdin.write(json.dumps(obj)+"\n");proc.stdin.flush()
 def recv(match_id):
  end=time.monotonic()+20
  while True:
   left=end-time.monotonic()
   if left<=0:_err("app-server request timed out")
   try: obj=messages.get(timeout=left)
   except queue.Empty:_err("app-server request timed out")
   if obj is None:_err("app-server closed before response")
   if isinstance(obj,dict) and obj.get("id")==match_id:return obj
 def rpc(req_id,method,params):
  send({"jsonrpc":"2.0","id":req_id,"method":method,"params":params})
  response=recv(req_id)
  if "error" in response:_err("app-server "+method+" failed")
  return response.get("result",{})
 try:
  rpc(1,"initialize",{"clientInfo":{"name":"chrs-router","version":"0.5"}})
  send({"jsonrpc":"2.0","method":"initialized","params":{}})
  allm={}; cursor=None; seen_cursors=set()
  for page in range(100):
   params={"includeHidden":True}
   if cursor is not None:params["cursor"]=cursor
   result=rpc(page+2,"model/list",params)
   rows=result.get("models",result.get("data",[]))
   if not isinstance(rows,list):_err("invalid model/list response")
   for x in rows:
    mid=(x.get("model") or x.get("id")) if isinstance(x,dict) else None
    if isinstance(mid,dict):mid=mid.get("id")
    raw_efforts=x.get("supportedReasoningEfforts",x.get("reasoningEfforts",x.get("efforts",[]))) if isinstance(x,dict) else None
    efforts=[e.get("reasoningEffort") if isinstance(e,dict) else e for e in raw_efforts] if isinstance(raw_efforts,list) else None
    if isinstance(mid,str) and isinstance(efforts,list):
     keep=[e for e in EFFORTS+["max","ultra"] if e in efforts]
     allm[mid]=sorted(set(allm.get(mid,[]))|set(keep),key=lambda e:(EFFORTS+["max","ultra"]).index(e))
   cursor=result.get("nextCursor",result.get("next_cursor"))
   if not cursor:break
   if not isinstance(cursor,str) or cursor in seen_cursors:_err("invalid or cyclic model/list pagination cursor")
   seen_cursors.add(cursor)
  else:_err("model/list pagination exceeded 100 pages")
 finally:
  try:
   if proc.stdin:proc.stdin.close()
  except Exception:pass
  if proc.poll() is None:
   try:proc.terminate();proc.wait(timeout=1)
   except Exception:
    try:proc.kill();proc.wait(timeout=1)
    except Exception:pass
 cat={"generated_utc":_utcnow().isoformat().replace("+00:00","Z"),"models":[{"id":mid,"efforts":efforts} for mid,efforts in sorted(allm.items())]}
 # Save only the authorized project cache.
 d=root/".chrs";d.mkdir(parents=True,exist_ok=True);dest=_project_path(root,".chrs/model-catalog.json")
 dest.write_text(json.dumps(cat,indent=2)+"\n",encoding="utf-8");return cat

def model_registry(root):
 root=_root(root)
 if _plugin_path(root):_err("project root is inside plugin storage")
 cat,available=_catalog(root);profiles=_profiles(root);state=_state(root)
 rows=[]
 for mid in sorted(available):
  p=profiles.get(mid)
  status=p.get("status","candidate") if p else "candidate"
  permitted=mid not in state["model_denylist"] and (not state["model_allowlist"] or mid in state["model_allowlist"])
  rows.append({"id":mid,"efforts":sorted(available[mid],key=lambda e:(EFFORTS+["max","ultra"]).index(e)),"profile_status":status,"policy_permitted":permitted,"automatic_candidate":status=="eligible" and permitted,"kinds":p.get("kinds",[]) if p else [],"complexities":p.get("complexities",[]) if p else [],"preference":p.get("preference") if p else None,"evidence":p.get("evidence") if p else "No capability profile; not automatically selected","measured_usage_cost":None})
 return {"generated_utc":cat["generated_utc"],"models":rows,"actual_agents_launched":0}

def main(argv=None):
 ap=argparse.ArgumentParser();sp=ap.add_subparsers(dest="cmd",required=True)
 for cmd in ("plan","validate"):
  q=sp.add_parser(cmd);q.add_argument("--root",required=True);q.add_argument("--request" if cmd=="plan" else "--plan",required=True)
  if cmd=="plan":q.add_argument("--catalog");q.add_argument("--save")
 q=sp.add_parser("registry");q.add_argument("--root",required=True)
 q=sp.add_parser("catalog");q.add_argument("--root",required=True);q.add_argument("--cli",required=True)
 a=ap.parse_args(argv)
 try:
  root=_root(a.root)
  if a.cmd=="catalog":out=refresh_catalog(root,a.cli)
  elif a.cmd=="registry":out=model_registry(root)
  elif a.cmd=="plan":
   req=json.loads(Path(a.request).read_text(encoding="utf-8-sig"));cat=json.loads(Path(a.catalog).read_text(encoding="utf-8-sig")) if a.catalog else None;out=build_plan(root,req,cat)
   if a.save:_project_path(root,a.save).parent.mkdir(parents=True,exist_ok=True);_project_path(root,a.save).write_text(json.dumps(out,indent=2)+"\n",encoding="utf-8")
  else:out=validate_plan(root,json.loads(Path(a.plan).read_text(encoding="utf-8-sig")))
  print(json.dumps(out));return 0
 except Exception as e:
  print(json.dumps({"error":str(e)},ensure_ascii=False),file=sys.stderr);return 2
if __name__=="__main__":raise SystemExit(main())
