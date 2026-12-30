"""Audit WebGPU frames against the same source landmarks and camera gate."""
import sys
sys.modules.setdefault('sounddevice',None)
from pathlib import Path
import cv2, mediapipe as mp, numpy as np, json
from scipy.spatial.transform import Rotation as R
from pack_expressions import MAG,IDS
from observe_idle import visual_signals

def rendered(path,net):
    im=cv2.imread(str(path))
    square=as_source(im)
    rgb=cv2.cvtColor(cv2.resize(square[:,140:500],(576,576),interpolation=cv2.INTER_CUBIC),cv2.COLOR_BGR2RGB)
    data=net.detect(mp.Image(image_format=mp.ImageFormat.SRGB,data=rgb))
    if not data.face_landmarks: return None
    lm=np.array([[p.x*360+140,p.y*360,p.z*360] for p in data.face_landmarks[0]])
    return lm,data.facial_transformation_matrixes[0],visual_signals(square,lm)

def as_source(im):
    return cv2.warpAffine(im,np.float32([[MAG,0,360-320.5*MAG],[0,MAG,383-169.5*MAG]]),(640,360),flags=cv2.INTER_LINEAR|cv2.WARP_INVERSE_MAP,borderMode=cv2.BORDER_CONSTANT,borderValue=(170,170,170))

def measures(p):
    def sep(a,b):return np.linalg.norm(p[...,a,:2]-p[...,b,:2],axis=-1)
    def mid(a,b):return .5*(p[...,a,:2]+p[...,b,:2])
    corners=np.stack([mid(33,133),mid(362,263)],-2)
    eye=corners.mean(-2)
    pupil=(p[...,[468,473],:2]-corners).mean(-2)
    lips=mid(13,14)
    dist=sep(61,291)
    return np.concatenate([eye,pupil,lips,sep([159,386],[145,374]),sep(13,14)[...,None],dist[...,None],(lips-mid(61,291))[...,1:]],axis=-1)

def export_fit(a,path):
    # Align local iris measurements with the tilted eye axis for each
    # clip. Positive dx is screen-right and positive dy is down.
    lm=a['lm']
    delta=measures(lm)-measures(a['points'])
    axis=(lm[:,362,:2]+lm[:,263,:2]-lm[:,33,:2]-lm[:,133,:2])/2
    axis/=np.linalg.norm(axis,axis=1)[:,None]
    dx,dy=delta[:,2:4].T
    c,s=axis.T
    table=np.column_stack([a['clip'],a['source'],c*dx+s*dy,c*dy-s*dx,delta[:,6:]])
    assert len(table)==2040 and np.isfinite(table).all()
    np.savetxt(path,table,delimiter=',',fmt=['%d']*2+['%.3f']*7,
        header='take,source_frame,iris_x,iris_y,lid_right,lid_left,gap,width,lift')

def report(a,frames):
    src=measures(a['lm'])
    web=measures(a['points'])
    err=web-src
    labels=['eyes_x','eyes_y','iris_offset_x','iris_offset_y','lips_x','lips_y','lid_screen_left','lid_screen_right','lip_gap','mouth_width','corner_lift']
    np.savetxt(frames/'errors.csv',np.column_stack([a['clip']+1,a['source'],a['frame'],err]),
        delimiter=',',fmt=['%d']*3+['%.3f']*len(labels),header='clip,source_frame,loop_frame,'+','.join(labels),comments='')
    l=a['lm']
    axis=(l[:,362,:2]+l[:,263,:2]-l[:,33,:2]-l[:,133,:2])/2
    axis/=np.linalg.norm(axis,axis=1)[:,None]
    crops=[]
    for i,frame in enumerate(a['frame']):
        crops.append([int(a['clip'][i]),int(a['source'][i]),int(frame),*src[i,:2],*src[i,4:6],float(32.48/-a['mat'][i,2,3]),*axis[i],
                      *web[i,:2],*web[i,4:6],float(32.48/-a['pose'][i,2,3])])
    (frames/'crops.json').write_text(json.dumps(crops,separators=(',',':')))

def run(folder,frames,model):
    cv2.setNumThreads(1)
    config=json.loads((folder/'sequence.json').read_text())
    opt=mp.tasks.vision.FaceLandmarkerOptions(base_options=mp.tasks.BaseOptions(
        model_asset_path=str(model),
        delegate=mp.tasks.BaseOptions.Delegate.CPU),num_faces=1,min_face_detection_confidence=.28,
        min_face_presence_confidence=.25,output_facial_transformation_matrixes=True)
    results=[]
    with mp.tasks.vision.FaceLandmarker.create_from_options(opt) as job:
        for k in sorted(config['regions'],key=lambda r: IDS.index(r['source'])):
            tag=k['source']
            i=IDS.index(tag)
            source=np.load(folder/(tag+'.npz'))
            lm=source['lm']
            mat=source['mat']
            signals=np.load(folder/(tag+'-pixels.npy'))
            for j in range(k['start'],360):
                frame=k['offset']+j-k['start']
                path=frames/f'{frame}.jpg'
                if not path.is_file():continue
                result=rendered(path,job)
                if result is None:
                    print("no face",frame)
                    continue
                pts,m,px=result
                results.append((i,j,frame,lm[j],pts,mat[j],m,signals[j],px))
    keys=('clip','source','frame','lm','points','mat','pose','signals','px')
    a=dict(zip(keys,map(np.stack,zip(*results))))
    np.savez(frames/'audit.npz',**a)
    report(a,frames)
    orig=measures(a['lm'])
    web=measures(a['points'])
    err=web-orig
    angles=R.from_matrix(a['pose'][:,:3,:3]).as_euler('YXZ',degrees=True)-R.from_matrix(a['mat'][:,:3,:3]).as_euler('YXZ',degrees=True)
    print('compared',len(results))
    print('MAE',np.mean(abs(err),axis=0).round(2))
    print('bias',err.mean(0).round(2))
    print('rotations',np.mean(abs(angles),axis=0).round(2))
    if len(results)<90:
        for i,z in enumerate(a['frame']):
            print(z,'eye xy / iris / lips xy',err[i,:6].round(1),'lid gap width',orig[i,6:10].round(1),'->',web[i,6:10].round(1),'rot',angles[i].round())
if __name__=='__main__':run(*(Path(s) for s in sys.argv[1:4]))
