"""Collect every frame's landmarks, blendshapes and rigid pose using the local CPU model."""
from pathlib import Path
import numpy as np
import sys
# No microphone backend for this offline, vision-only job.
sys.modules.setdefault("sounddevice", None)
import cv2, mediapipe as mp

def observe(movie, model, out):
    opt=mp.tasks.vision.FaceLandmarkerOptions(
        base_options=mp.tasks.BaseOptions(model_asset_path=str(model),delegate=mp.tasks.BaseOptions.Delegate.CPU),
        num_faces=1,min_face_detection_confidence=.28,min_face_presence_confidence=.25,
        output_face_blendshapes=True,output_facial_transformation_matrixes=True)
    cap=cv2.VideoCapture(str(movie))
    assert cap.get(cv2.CAP_PROP_FPS)==24 and cap.get(cv2.CAP_PROP_FRAME_COUNT)==360
    points=np.full((360,478,3),np.nan)
    matrix=np.full((360,4,4),np.nan)
    values={}
    with mp.tasks.vision.FaceLandmarker.create_from_options(opt) as job:
        for i in range(360):
            ok,frame=cap.read()
            assert ok and frame.shape[:2]==(360,640)
            for x0,y0,side in ((140,0,360),(80,0,480),(175,12,290)):
                square=cv2.copyMakeBorder(frame,0,140,0,0,cv2.BORDER_REPLICATE)[y0:y0+side,x0:x0+side]
                rgb=cv2.cvtColor(cv2.resize(square,(576,576),interpolation=cv2.INTER_CUBIC),cv2.COLOR_BGR2RGB)
                result=job.detect(mp.Image(image_format=mp.ImageFormat.SRGB,data=rgb))
                if not result.face_landmarks: continue
                points[i]=[[p.x*side+x0,p.y*side+y0,p.z*side] for p in result.face_landmarks[0]]
                for k in result.face_blendshapes[0]: values.setdefault(k.category_name,np.full(360,np.nan))[i]=k.score
                matrix[i]=result.facial_transformation_matrixes[0]
                break
    cap.release()
    print(movie.stem,'missing',np.flatnonzero(~np.isfinite(points[:,0,0])),flush=True)
    np.savez(out,lm=points,mat=matrix,**values)

def teeth_area(frame,p):
    """Visible enamel area divided by squared mouth width, independent of distance."""
    # Test the union of the upper and lower inner-lip contours with an
    # antialiased edge ramp. Exclude bright but saturated highlights on lips.
    inner=p[[78,191,80,81,82,13,312,311,310,415,308,324,318,402,317,14,87,178,88,95],:2]
    width=np.linalg.norm(p[61,:2]-p[291,:2])
    x,y,w,h=cv2.boundingRect(inner.astype('f'))
    patch=frame[y:y+h,x:x+w]
    mask=np.zeros((h,w),np.uint8)
    cv2.fillPoly(mask,[np.rint(inner-[x,y]).astype(np.int32)],255,lineType=cv2.LINE_AA)
    b,g,r=cv2.split(patch.astype(float))
    enamel=np.clip((g-124)/48,0,1)*np.clip((56-r+b)/30,0,1)
    return (enamel*mask).sum()/(255*max(1,width**2))

def visual_signals(frame, p):
    b,g,r=cv2.split(frame.astype(np.int16))
    white=(b>200)&(g>192)&(b-r>1)&(r>179)
    skin=(r-b>25)&(r>108)&(g>55)
    # Tank-top edges and exposed shoulders move independently of the face.
    y,x=np.nonzero(white[329:])
    x=x[(x>=110)&(x<530)]
    outer=[np.percentile(x[x<320],4) if (x<320).sum()>65 else np.nan,
           np.percentile(x[x>320],96) if (x>320).sum()>65 else np.nan]
    heights=np.where(skin[241:].any(0),skin[241:].argmax(0)+241,np.nan)
    shoulder=[]
    for side in (0,1):
        col=heights[::1-2*side][:270]
        good=np.flatnonzero(np.isfinite(col))
        if not len(good):
            shoulder.append(np.nan)
            continue
        x=good[0]+45
        v=col[x-18:x+18]
        shoulder.append(np.nanmedian(v) if np.isfinite(v).sum()>8 else np.nan)
    # Corneal flash and visible sclera. Warp the sampling window into eye
    # coordinates to measure iris location even when she tilts her head.
    eyes=[]
    for l,h,t,u,c in [(33,133,159,145,468),(362,263,386,374,473)]:
        corner=p[[l,h],:2]
        centre=corner.mean(0)
        right=corner[1]-corner[0]
        right/=np.linalg.norm(right)
        down=np.array([-right[1],right[0]])
        scale=np.clip(np.linalg.norm(p[33,:2]-p[263,:2])/96,.75,1.55)
        w=np.linalg.norm(corner[1]-corner[0])
        xx,yy=np.meshgrid(np.linspace(-.53,.53,59),np.linspace(-.39,.33,39))
        coord=centre+right*(xx*w)[...,None]+down*(yy*30*scale)[...,None]
        patch=cv2.remap(frame,coord.astype('f'),None,cv2.INTER_CUBIC).astype(float)
        bl,gr,red=patch.transpose(2,0,1)
        iris=(p[c,:2]-centre)@np.column_stack([right,down])
        up=(p[t,:2]-centre)@down
        low=(p[u,:2]-centre)@down
        mask=(yy*30*scale>up-2.0)&(yy*30*scale<low+1.)&(np.abs(xx)<.47)
        # Eye whites and iris share a cool tint under the flash.
        visible=mask & (bl>red-4)&(bl>64)
        weight=(np.clip((bl-red+8)/24,0,1)*np.clip((185-gr)/65,0,1)*np.clip((bl-47)/38,0,1))*mask
        x=xx*w; y=yy*30*scale
        weight*=np.exp(-.5*((x-iris[0])/(6*scale))**2)
        sx=(x*weight).sum()/max(1,weight.sum())
        sy=(y*weight).sum()/max(1,weight.sum())
        eyes.extend([visible.sum()/100.,weight.sum()/100.,sx,sy,iris[0],iris[1],low-up,w])
    return np.array([*outer,*shoulder,*eyes,teeth_area(frame,p)])

def measure_pixels(path, out):
    lm=np.load(out/(path.stem[-8:]+'.npz'))['lm']
    cap=cv2.VideoCapture(str(path))
    values=np.stack([visual_signals(cap.read()[1],p) for p in lm])
    cap.release()
    np.save(out/(path.stem[-8:]+'-pixels.npy'),values)

if __name__=='__main__':
    cv2.setNumThreads(1)
    directory=Path(sys.argv[1])
    directory.mkdir(exist_ok=True,parents=True)
    for path in sys.argv[3:]:
        p=Path(path)
        if sys.argv[2] != '--pixels':
            observe(p,Path(sys.argv[2]),directory/(p.stem[-8:]+'.npz'))
        measure_pixels(p,directory)
