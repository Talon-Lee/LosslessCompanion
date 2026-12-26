"""Bit-exactness and transport tests for lcaudio, run against the null device."""
import ctypes as C, os, subprocess, sys, time, tempfile, hashlib, re
import numpy as np
HERE = os.path.dirname(os.path.abspath(__file__))
DIR = tempfile.mkdtemp(prefix="lct")
CAP = os.path.join(DIR, "capture.raw")
os.environ["LC_NULL_CAPTURE"] = CAP
class Info(C.Structure): _fields_=[("duration",C.c_double),("totalFrames",C.c_int64),("sampleRate",C.c_int32),("bits",C.c_int32),("channels",C.c_int32),("kind",C.c_int32),("bitrate",C.c_int32),("hasCover",C.c_int32),("codec",C.c_char*24),("container",C.c_char*24)]
class State(C.Structure): _fields_=[("state",C.c_int32),("error",C.c_int32),("token",C.c_int64),("ended",C.c_int64),("position",C.c_double),("duration",C.c_double)]+[(n,C.c_int32) for n in "srcRate srcBits srcKind srcChannels outRate outValid outContainer outExclusive resampled bitPerfect bufferFrames underruns hr gen nextQueued reserved".split()]+[("device",C.c_char*256)]
class Levels(C.Structure): _fields_=[(n,C.c_float) for n in "rl rr pl pr".split()]
L = C.CDLL(os.path.join(HERE, "../out/liblcaudio.so"))
L.lc_create.restype=C.c_void_p
for n in "destroy pause resume stop release".split(): getattr(L,"lc_"+n).argtypes=[C.c_void_p]
L.lc_set_output.argtypes=[C.c_void_p,C.c_char_p]+[C.c_int32]*4
L.lc_play.argtypes=[C.c_void_p,C.c_char_p,C.c_double,C.c_int64,C.c_int32]
L.lc_set_next.argtypes=[C.c_void_p,C.c_char_p,C.c_int64]
L.lc_seek.argtypes=[C.c_void_p,C.c_double]
L.lc_state.argtypes=[C.c_void_p,C.POINTER(State)]; L.lc_levels.argtypes=[C.c_void_p,C.POINTER(Levels)]
L.lc_probe.argtypes=[C.c_char_p,C.POINTER(Info),C.c_void_p,C.c_void_p]
L.lc_md5.argtypes=[C.c_char_p,C.c_char_p,C.c_char_p,C.c_void_p]; L.lc_md5.restype=C.c_int64

def make(name, rate, bits, secs, seed, codec):
    rng=np.random.default_rng(seed); n=int(rate*secs)
    x=rng.integers(-(1<<(bits-2)),1<<(bits-2),size=(n,2),dtype=np.int64)
    raw=(x<<(32-bits)).astype("<i4").tobytes()
    out=os.path.join(DIR,name)
    sf={"flac":["-c:a","flac","-sample_fmt","s16" if bits==16 else "s32"],"alac":["-c:a","alac","-sample_fmt","s16p" if bits==16 else "s32p"],
        "wav":["-c:a","pcm_s%dle"%bits],"aiff":["-c:a","pcm_s%dbe"%bits],"wv":["-c:a","wavpack","-sample_fmt","s16p" if bits==16 else "s32p"]}[codec]
    extra=["-bits_per_raw_sample",str(bits)] if codec in("flac","alac","wv") else []
    subprocess.run(["ffmpeg","-v","error","-y","-f","s32le","-ar",str(rate),"-ac","2","-i","-",*sf,*extra,out],input=raw,check=True)
    return out.encode(), x
def st():
    s=State(); L.lc_state(E,C.byref(s)); return s
def wait(f,t=20):
    e=time.time()+t
    while time.time()<e:
        s=st()
        if f(s): return s
        time.sleep(.004)
    raise SystemExit("timeout: state=%d err=%d tok=%d pos=%.3f"%(st().state,st().error,st().token,st().position))
def captured(skip, container):
    b=open(CAP,"rb").read()[skip:]
    if container==16: return np.frombuffer(b,"<i2").reshape(-1,2).astype(np.int64)
    if container==24:
        a=np.frombuffer(b,np.uint8).reshape(-1,3).astype(np.int64); v=a[:,0]|a[:,1]<<8|a[:,2]<<16
        return np.where(v>=1<<23,v-(1<<24),v).reshape(-1,2)
    return np.frombuffer(b,"<i4").reshape(-1,2).astype(np.int64)
size=lambda: os.path.getsize(CAP) if os.path.exists(CAP) else 0
ok=lambda n,c: print(("ok   " if c else "FAIL ")+n) or (c or FAILS.append(n))
FAILS=[]

os.environ["LC_NULL_SPEED"]="8"
E=L.lc_create(); L.lc_set_output(E,b"",1,40,1,0)
tok=0
for codec,ext in [("flac","flac"),("alac","m4a"),("wav","wav"),("aiff","aiff"),("wv","wv")]:
    for rate,bits in [(44100,16),(96000,24),(192000,24)]:
        p,x=make(f"{codec}{rate}{bits}.{ext}",rate,bits,2.3,rate+bits,codec); tok+=1
        i=Info(); L.lc_probe(p,C.byref(i),None,None)
        at=size(); L.lc_play(E,p,0,tok,0); s=wait(lambda s:s.state==2); L.lc_state
        wait(lambda s:s.ended==tok); y=captured(at,bits)
        ok(f"{codec} {rate}/{bits} bit exact (probe {i.sampleRate}/{i.bits}, flag {s.bitPerfect})", (i.sampleRate,i.bits)==(rate,bits) and s.bitPerfect==1 and s.outRate==rate and np.array_equal(x,y))
# gapless, same format
a,xa=make("ga.flac",44100,16,3.01,1,"flac"); b,xb=make("gb.m4a",44100,16,2.02,2,"alac")
at=size(); L.lc_play(E,a,0,101,0); L.lc_set_next(E,b,102)
wait(lambda s:s.token==102); wait(lambda s:s.ended==102); ok("gapless flac->alac",np.array_equal(np.vstack([xa,xb]),captured(at,16)))
# format change
c,xc=make("gc.flac",96000,24,1.5,3,"flac")
at=size(); L.lc_play(E,a,0,111,0); L.lc_set_next(E,c,112); s=wait(lambda s:s.token==112 and s.outRate>0); ok("reopens at 96/24",s.outRate==96000 and s.outValid==24)
wait(lambda s:s.ended==112); ok("both tracks complete across the change", np.array_equal(xa,captured(at,16)[:len(xa)]) and np.array_equal(xc,captured(at+len(xa)*4,24)))
# next set late, after the decoder has already finished the file
L.lc_play(E,b,0,121,0); wait(lambda s:s.position>1.2); at0=size(); L.lc_set_next(E,a,122); wait(lambda s:s.token==122); wait(lambda s:s.ended==122); ok("late next",True)
# changed next while already decoded
at=size(); L.lc_play(E,b,0,131,0); L.lc_set_next(E,a,132); wait(lambda s:s.nextQueued==1); L.lc_set_next(E,c,133); s=wait(lambda s:s.token!=131); ok("replaced next track",s.token==133)
# seek exact
for f,x,name,cont in [(a,xa,"flac",16),(b,xb,"alac",16),(c,xc,"flac24",24)]:
    L.lc_stop(E); wait(lambda s:s.state==0); at=size(); r=96000 if cont==24 else 44100
    L.lc_play(E,f,1.0,141,1); wait(lambda s:s.state==3); ok(f"{name} opens paused at 1.0", abs(st().position-1)<.001)
    L.lc_resume(E); wait(lambda s:s.ended==141); ok(f"{name} start offset is sample exact", np.array_equal(x[r:],captured(at,cont)))
# near the end, where the FLAC parser sees few headers and could take music for one
L.lc_check.argtypes=[C.c_char_p]
t=np.arange(96000*12)/96000; q=np.stack([np.sin(t*2*np.pi*f)*(.4+.3*np.sin(t*3))*2**22 for f in (220,331)],1); q=np.rint(q).astype(np.int64)
def ending(k):
    n=len(q)-k*700; d=np.zeros((n,2),np.int64) if k%2 else q[:n]; p=os.path.join(DIR,f"end{k}.flac")
    subprocess.run(["ffmpeg","-v","error","-y","-f","s32le","-ar","96000","-ac","2","-i","-","-c:a","flac","-compression_level","0","-sample_fmt","s32","-bits_per_raw_sample","24",p],input=(d*256).astype("<i4").tobytes(),check=True)
    return p.encode(), d
ends=[ending(k) for k in range(12)]
ok("ends of hi-res flac files are readable", [L.lc_check(p) for p,_ in ends]==[0]*12)
p,d=ends[0]; L.lc_stop(E); wait(lambda s:s.state==0); at=size(); L.lc_play(E,p,(len(d)-4096)/96000,145,0); wait(lambda s:s.ended==145); ok("last samples of a hi-res flac",np.array_equal(d[-4096:],captured(at,24)))
L.lc_play(E,a,0,171,0); wait(lambda s:s.position>.3); L.lc_pause(E); wait(lambda s:s.state==3); p0=st().position; at=size(); L.lc_seek(E,2.0); wait(lambda s:abs(s.position-2)<.001); L.lc_resume(E); wait(lambda s:s.ended==171)
ok("seek while paused is sample exact", np.array_equal(xa[88200:],captured(at,16)))
# release and resume keeps place and next
L.lc_play(E,a,0,161,0); L.lc_set_next(E,b,162); wait(lambda s:s.position>1); L.lc_release(E); s=wait(lambda s:s.state==3 and s.outRate==0); p=s.position; time.sleep(.1); L.lc_resume(E); s=wait(lambda s:s.state==2); ok("release/resume keeps place",abs(s.position-p)<.4 and s.token==161); wait(lambda s:s.ended==162)
L.lc_play(E,b"/nope.flac",0,176,0); s=wait(lambda s:s.state==4); ok("missing file reports",s.error==1 and s.token==176)
m,sm=C.create_string_buffer(16),C.create_string_buffer(16); n=L.lc_md5(c,m,sm,None); ok("flac md5 matches stored",n==len(xc) and m.raw==sm.raw!=bytes(16))
L.lc_stop(E)
# levels follow a known sine, and drift of the clock
subprocess.run(["ffmpeg","-v","error","-y","-f","lavfi","-i","sine=1000:r=48000:d=3","-af","volume=8dB,pan=stereo|c0=c0|c1=0.5*c0","-sample_fmt","s16",DIR+"/s.flac"],check=True)
L.lc_play(E,(DIR+"/s.flac").encode(),0,181,0); wait(lambda s:s.position>.5); v=Levels(); L.lc_levels(E,C.byref(v)); ok("levels L=%.3f R=%.3f"%(v.rl,v.rr), abs(v.rl/2-v.rr)<.002 and v.rl>.1)
L.lc_destroy(E)
print("failures:",FAILS); sys.exit(bool(FAILS))
