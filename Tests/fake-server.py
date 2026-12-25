import http.server,socketserver,time,re,sys,threading
SIZE=1500<<20; T0=[None]; N=[0]; lock=threading.Lock(); free=[time.time()]
class H(http.server.BaseHTTPRequestHandler):
    protocol_version='HTTP/1.1'
    def log_message(s,*a): pass
    def do_GET(s):
        N[0]+=1; m=s.path.rsplit('/',1)[-1]; r=re.match(r'bytes=(\d+)-(\d*)',s.headers.get('Range','bytes=0-')); a=int(r[1])
        if m=='count': b=str(N[0]).encode(); N[0]=0; T0[0]=None; s.send_response(200); s.send_header('Content-Length',len(b)); s.end_headers(); s.wfile.write(b); return
        size=SIZE if m!='shrunk' else 20<<20
        if T0[0] is None: T0[0]=time.time()
        def silent(): t=time.time()-T0[0]; return m=='stall' and 6<t<86
        while silent(): time.sleep(.2)
        if a>=size or m=='gone416': s.send_response(416); s.send_header('Content-Length','0'); m!='gone416' and s.send_header('Content-Range','bytes */%d'%size); s.send_header('Connection','close'); s.end_headers(); return
        e=min(size-1,int(r[2])) if r[2] else size-1
        time.sleep(1.8); s.send_response(206); s.send_header('Content-Range','bytes %d-%d/%d'%(a,e,size)); s.send_header('Content-Length',e-a+1); s.send_header('Connection','close'); s.end_headers()
        left=e-a+1; b=b'x'*32768
        try:
            while left>0:
                while silent(): time.sleep(.2)
                with lock:
                    n=time.time(); free[0]=max(free[0],n)+len(b)/2.5e6; w=free[0]-n
                time.sleep(max(0,w)); s.wfile.write(b[:min(left,len(b))]); left-=len(b)
        except Exception: pass
class S(socketserver.ThreadingMixIn,http.server.HTTPServer): daemon_threads=True; request_queue_size=128
S(('127.0.0.1',8874),H).serve_forever()
