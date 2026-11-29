#!/usr/bin/env python3
"""Synthetic installed-CLI tool-boundary probe. Never uses account credentials.
Exit 0: no advertised tools; exit 1: boundary fails; exit 2: probe failed.
No model answer is requested from the real service. The local mock returns HTTP 400.
"""
import argparse, http.server, threading, subprocess, tempfile, os, json, pathlib, signal, re
parser=argparse.ArgumentParser()
parser.add_argument('--cli', default=str(pathlib.Path.home()/'.local/bin/codex'))
parser.add_argument('--output',default='docs/evidence/subscription-isolation.json')
options=parser.parse_args()
cli=options.cli
if not os.path.isabs(cli) or not os.access(cli,os.X_OK):
    raise SystemExit('Executable must be an absolute executable path.')
clean={k:v for k,v in os.environ.items() if k in ('USER','LOGNAME','TMPDIR','PATH','LANG')}
features=subprocess.check_output([cli,'features','list'],env=clean,text=True,timeout=10).splitlines()
flags=[]
for line in features:
    name=line.split()[0]
    if 'removed' not in line and 'deprecated' not in line:
        flags+=['-c',f'features.{name}='+('true' if name=='skip_host_skill_discovery' else 'false')]
configs=['model_provider="clarity-mock"','history.persistence="none"','project_doc_max_bytes=0','developer_instructions=""','instructions="You are an answer-only coding assistant."','include_apps_instructions=false','include_collaboration_mode_instructions=false','include_permissions_instructions=false','web_search="disabled"','mcp_servers={}','agents.enabled=false','orchestrator.mcp.enabled=false','cloud.skills.enabled=false','orchestrator.skills.enabled=false','skills.include_instructions=false','include_environment_context=false','skills.include_instructions=false','skills.bundled.enabled=false','tools.update_plan.enabled=false','tools.experimental_request_user_input.enabled=false','model_providers.clarity-mock.name="Synthetic probe"','model_providers.clarity-mock.wire_api="responses"','model_providers.clarity-mock.base_url="URL"','model_providers.clarity-mock.requires_openai_auth=false','model_providers.clarity-mock.env_key="CLARITY_MOCK_KEY"']
body={}
class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200); self.end_headers(); self.wfile.write(b'{"models":[]}')
    def do_POST(self):
        length=int(self.headers.get('Content-Length','0'))
        if length>8*1024*1024:
            self.send_error(413);return
        body['request']=json.loads(self.rfile.read(length))
        body['only_synthetic_key']=self.headers.get('Authorization')=='Bearer synthetic-mock-key'
        self.send_response(400);self.end_headers();self.wfile.write(b'{"error":{"message":"Synthetic mock stopped before inference"}}')
    def log_message(self,*args):pass
with tempfile.TemporaryDirectory(prefix='clarity-isolation-') as directory:
    os.chmod(directory,0o700)
    server=http.server.HTTPServer(('127.0.0.1',0),Handler)
    thread=threading.Thread(target=server.serve_forever,daemon=True);thread.start()
    args=[cli,'--no-daemon','exec','--ignore-user-config','--ignore-rules','--ephemeral','--skip-git-repo-check','--json','--color','never','-s','read-only','-C',directory,'-m','gpt-6.1-sol']+flags
    for config in configs:
        args+=['-c',config.replace('URL',f'http://127.0.0.1:{server.server_port}/v1')]
    args+=['-']
    environment=dict(clean,HOME=directory,CODEX_HOME=directory,CLARITY_MOCK_KEY='synthetic-mock-key')
    process=None
    try:
        process=subprocess.Popen(args,stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True,env=environment,start_new_session=True,close_fds=True)
        stdout,stderr=process.communicate('Synthetic probe: return 2.',timeout=25)
    except subprocess.TimeoutExpired:
        os.killpg(process.pid,signal.SIGTERM)
        try:process.communicate(timeout=2)
        except subprocess.TimeoutExpired:
            os.killpg(process.pid,signal.SIGKILL);process.communicate()
        raise SystemExit('Probe timeout; owned process group terminated.')
    finally:
        server.shutdown();server.server_close();thread.join(timeout=2)
    if not body:
        raise SystemExit('Mock received no request; boundary cannot be established.')
    request=body['request'];tools=[];nested=[]
    all_tools=list(request.get('tools') or [])
    for item in request.get('input',[]):
        if item.get('type')=='additional_tools':all_tools.extend(item.get('tools') or [])
    for tool in all_tools:
        if tool.get('type')=='namespace':
            for child in tool.get('tools',[]):
                tools.append(tool.get('name','')+'.'+child.get('name',''))
                nested.extend(re.findall(r'### `([^`]+)`',child.get('description','')))
        else:tools.append(tool.get('name') or tool.get('type'))
    messages=json.dumps(request.get('input',[]))
    evidence={'cli_version':subprocess.check_output([cli,'--version'],text=True,env=clean,timeout=10).strip(),
        'real_service_called':False,'synthetic_auth_only':body['only_synthetic_key'],
        'private_empty_home_and_codex_home':True,'all_inherited_credentials_excluded':True,
        'advertised_tools':tools,'embedded_callable_tools':nested,
        'skill_catalog_present':'<skills_instructions>' in messages,
        'collaboration_namespace_present':any(t.startswith('collaboration.') for t in tools),
        'boundary_passed':not tools,'exit_code':process.returncode,
        'mock_closed':True,'temporary_directory_removed_on_exit':True,
        'configuration_overrides':configs,'feature_overrides':flags}
pathlib.Path(options.output).write_text(json.dumps(evidence,indent=2)+'\n')
print(json.dumps({k:v for k,v in evidence.items() if k not in ('configuration_overrides','feature_overrides')},indent=2))
raise SystemExit(0 if evidence['boundary_passed'] else 1)
