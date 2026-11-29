#!/usr/bin/env python3
"""Runs native URLSession against deterministic local streams; no model or credits."""
import http.server, json, os, subprocess, threading, time, sys
seen=[]
class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self,*args): pass
    def do_POST(self):
        body=json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        seen.append((self.path,dict(self.headers),body))
        if self.path.startswith('/error'):
            self.send_response(401);self.end_headers();return
        if self.path.startswith('/redirect'):
            self.send_response(302);self.send_header('Location','http://127.0.0.1:1/should-not-request');self.end_headers();return
        self.send_response(200);self.send_header('Content-Type','application/x-ndjson' if self.path.endswith('/api/chat') else 'text/event-stream');self.end_headers()
        if self.path.startswith('/cancel'): time.sleep(1)
        if self.path.endswith('/api/chat'):
            chunks=[b'{"message":{"content":"local ' , b'answer"},"done":false}\n', b'{"done":true}\n']
        else:
            value='café 🧠'
            data=('data: '+json.dumps({'type':'response.output_text.delta','delta':value},ensure_ascii=False)+'\r\n\r\n').encode()
            idx=data.index(b'\xc3')+1
            chunks=[data[:idx],data[idx:],b'data: {"type":"response.completed"}\r\n\r\n']
        try:
            for chunk in chunks:self.wfile.write(chunk);self.wfile.flush();time.sleep(.02)
        except (BrokenPipeError,ConnectionResetError): pass
server=http.server.ThreadingHTTPServer(('127.0.0.1',0),Handler)
thread=threading.Thread(target=server.serve_forever,daemon=True);thread.start()
exe=sys.argv[1] if len(sys.argv)>1 else 'build/transport-tests'
base=f'http://127.0.0.1:{server.server_port}'
results=[]
def run(path='',provider='openai',extra=None):
    env=os.environ.copy();env.update(extra or {})
    proc=subprocess.run([exe,base+path,provider],capture_output=True,text=True,timeout=12,env=env)
    assert proc.returncode==0,(proc.stdout,proc.stderr)
    events=[json.loads(line) for line in proc.stdout.splitlines()]
    assert all('mock-test-key' not in json.dumps(e) for e in events),'secret echoed'
    return events
try:
    events=run();assert [e['type'] for e in events]==['status','context','started','delta','done'],events
    assert events[-1]['text']=='café 🧠',events
    body=seen[-1][2];assert body['store'] is False and body['reasoning']=={'effort':'none'} and body['model']=='gpt-5.4-mini'
    assert 'Do not provide brute-force code' in body['instructions'];results.append('OpenAI native request + fragmented Unicode SSE')
    events=run(extra={'PC_MODE':'think'});assert events[-1]['type']=='done';assert seen[-1][2]['reasoning']=={'effort':'high'};results.append('Think mode high reasoning')
    events=run('/error');assert events[-1]['type']=='error' and 'Authentication' in events[-1]['message'];results.append('HTTP authentication error')
    events=run('/redirect');assert events[-1]['type']=='error';results.append('Redirect rejected')
    events=run('', 'ollama');assert events[-1]['type']=='done' and events[-1]['text']=='local answer';assert seen[-1][2]['think'] is False;assert 'Authorization' not in seen[-1][1];results.append('Ollama NDJSON + no auth header')
    for provider in ('openai','ollama'):
        before=len(seen);events=run(provider=provider,extra={'PC_HISTORY':'1'});assert [e['type'] for e in events].count('done')==2
        first,follow=seen[before:];serialized=json.dumps(follow[2]);assert 'Given an array of integers' in serialized and ('café' in serialized or 'caf\\u00e9' in serialized or 'local answer' in serialized)
        assert 'DO_NOT_RETAIN_OCR' not in serialized and 'c3ludGhldGlj' not in serialized
        if provider=='openai': assert first[2]['input'][0]['content'][1]['type']=='input_image'
        results.append(provider+' image-turn followup retains text/answer without prior screenshot or OCR')
    events=run('/cancel',extra={'PC_CANCEL_AFTER':'0.1'});assert events[-1]['type']=='canceled',events;results.append('Native URLSession cancellation')
finally:
    server.shutdown();server.server_close();thread.join()
print(json.dumps({'passed':results,'liveInference':'unverified; no credentials used','server':'closed'},indent=2))
