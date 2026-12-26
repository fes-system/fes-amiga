import wave,numpy as np,sys
w=wave.open(sys.argv[1]);r=w.getframerate();o=np.frombuffer(w.readframes(w.getnframes()),'<i2').reshape(-1,2).astype(float)
print(r,len(o)/r)
env=[np.abs(o[i:i+r//2]).mean() for i in range(0,len(o),r//2)];print([int(e) for e in env])
for f in sys.argv[2:]:
    t=wave.open(f);T=np.frombuffer(t.readframes(44100*200),'<i2').reshape(-1,2).astype(float)
    # Loud half second pieces of the output, resampled to 44100, looked for in the track
    for i in range(0,len(o)-r//2,r):
        p=o[i:i+r//2]
        if np.abs(p).mean()<50: continue
        n=22050;x=np.arange(n)*r/44100
        q=np.stack([np.interp(x,np.arange(len(p)),p[:,c]) for c in(0,1)],1)
        N=1<<24;L=len(T)
        c=sum(np.fft.irfft(np.fft.rfft(T[:,k],N)*np.conj(np.fft.rfft(q[:,k]-q[:,k].mean(),N)),N) for k in(0,1))[:L-n]
        k=int(np.argmax(np.abs(c)));s=T[k:k+n];
        for ch in(0,1): 
            g=(s[:,ch]*q[:,ch]).sum()/(s[:,ch]**2).sum() if s[:,ch].any() else 0
            print(f[-5:],'t=%.2f'%(i/r),'track %.4f s'%(k/44100),'ch',ch,'gain %.3f'%g,'corr %.4f'%np.corrcoef(s[:,ch],q[:,ch])[0,1])
