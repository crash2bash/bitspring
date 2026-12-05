import os,pathlib,subprocess,time,sys,re
d=pathlib.Path(__file__).resolve().parent;h=d/'data-home';bin=d/'install/BitSpring.app/Contents/MacOS'
def start(name,exe):
 f=(d/(name+'.log')).open('w'); e=dict(os.environ,HOME=str(h),CFFIXED_USER_HOME=str(h),TMPDIR=str(d/'tmp'))
 p=subprocess.Popen(['/usr/bin/sandbox-exec','-f',str(d/'local.sb'),str(bin/exe),'-NSQuitAlwaysKeepsWindows','NO','-ApplePersistenceIgnoreState','YES'],env=e,stdout=f,stderr=f,start_new_session=True);(d/'pid').write_text(str(p.pid));return p
def cmd(*args):
 return subprocess.check_output([d/'ax',(d/'pid').read_text(),*map(str,args)],text=True)
def snap(name):
 s=cmd('dump');(d/(name+'.txt')).write_text(s);return s
def match(s,rx,n=0):
 lines=[x for x in s.splitlines() if re.search(rx,x)]
 if not len(lines)>n:raise ValueError(('not found',rx))
 return int(lines[n].split()[0])
def press(tag,rx,n=0):
 s=snap('before-'+tag);ix=match(s,rx,n);print(tag,cmd('press',ix),flush=True);time.sleep(.5);return snap(tag)
if __name__=='__main__':
 if sys.argv[1]=='open':print(start(*sys.argv[2:]).pid)
 elif sys.argv[1]=='snap':print(snap(sys.argv[2]))
 elif sys.argv[1]=='click':print(press(*sys.argv[2:]))
 else:print(cmd(*sys.argv[1:]))
