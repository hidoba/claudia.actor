"""Fit six 640x360 expression takes to the studio rig. All coordinates in mm."""
import json
import struct
import sys
from pathlib import Path
import numpy as np
from scipy.ndimage import gaussian_filter1d, median_filter
from scipy.spatial.transform import Rotation as R

ROOT = Path(__file__).resolve().parents[1]
IDS = ('ef8621c8','bf702ebf','0470b5c9','e24532e5','644dfa2d','7170e7ac')
# Take indices in the calibration files stay in upload order.
PLAY_ORDER = (0,4,1,2,3,5)
CHANNELS = [s.strip() for s in (ROOT/'core/types.zig').read_text().split('pub const Channel = enum {')[1].split('}')[0].split(',') if s.strip()]
FPS = 24
N = 360
CAM = np.array([-4.675273,-44.373718,1214.436597])
PIVOT = np.fromfile(ROOT/'core/performance.bin','<f4',12,offset=16).reshape(4,3)
START = np.fromfile(ROOT/'core/arms.bin','<f4',28,offset=44).reshape(4,7)
EYES = np.array([-.015,-.26,-14.175])
MAG = 2.26

def smooth(a,s=.85):
    return gaussian_filter1d(a,s,axis=0,mode='nearest')

def sat(a):
    return np.clip(a,0,1)

def ease(a):
    x=sat(a)
    return x*x*(3-2*x)

def filt(a,s=1.6):
    ok=np.flatnonzero(np.isfinite(a))
    return smooth(median_filter(np.interp(np.arange(N),ok,a[ok]),5,mode='nearest'),s)

def compose(r, p):
    return np.column_stack((R.from_matrix(r).as_quat(canonical=True),p))

def mv(m,v):
    return np.einsum('tij,tj->ti',m,v)

BASE=R.from_quat(START[:,:4]).as_matrix()
ROOT_POSITION=START[0,4:]+np.array([.0,9.,12.])
# A single bind pose defines the three fixed-length links. Every take,
# including its in-between poses, rotates around the same torso pivot.
LINKS=np.stack([BASE[i].T@(START[i+1,4:]-START[i,4:]) for i in range(3)])

# The visible rig ends at the lower spine. Extend it to one fixed
# pelvic pivot so the deep bend has a full trunk to rotate around.
LUMBAR = np.array([0.,240.,-55.])
HIP = ROOT_POSITION-LUMBAR

def lumbar(angle):
    return HIP+R.from_euler('x',angle[:,None]).as_matrix()@LUMBAR

def forward(rot,root):
    pos=[root]
    for m,link in zip(rot,LINKS):
        pos.append(pos[-1]+m@link)
    return pos

def link_samples(g):
    rotations=[R.from_quat(g[:,k:k+4]).as_matrix() for k in (86,93,100,107)]
    # Interpolate the angle rather than shortening the lumbar link in a join.
    angle=np.arctan2(g[:,92]-HIP[2],g[:,91]-HIP[1])-np.arctan2(LUMBAR[2],LUMBAR[1])
    for k,pos in zip((90,97,104,111),forward(rotations,lumbar(angle))):
        g[:,k:k+3]=pos
    head=rotations[-1]
    eye=g[:,111:114]+head@(EYES-PIVOT[3])
    local=mv(head.transpose(0,2,1),CAM-eye)
    g[:,127]=np.arctan2(local[:,0],local[:,2])
    g[:,128]=np.arcsin(local[:,1]/np.linalg.norm(local,axis=1))

def joints(p,mat,px,tag):
    # Calibrated rotation only. Monocular face depth jumps at profile and
    # cannot give a reliable world translation for the spine or the skull.
    angles=R.from_matrix(mat[:,:3,:3]).as_rotvec()
    a=smooth(median_filter(angles,size=(3,1),mode='nearest'),1.13)
    turn=a@np.array([[1.04,-.017,.013],[-.033,1.26,.124],[.020,-.15,.98]])+[-.264,.028,-.028]
    # Take three ends in a head tilt with the shoulders drawn up.
    # Preserve the measured eye line by extending the neck through the
    # rotation of the cervical joints. The chest stays on its lumbar arc.
    if tag=='0470b5c9':
        t=np.arange(N)
        settle=ease((t-294)/33)
        rise=ease((t-264)/26)*(1-ease((t-301)/35))
        turn[:,0]-=.069*settle+.081*rise
        turn[:,1]+=.012*settle
        turn[:,2]-=.011*settle
    head=R.from_rotvec(turn).as_matrix()@BASE[3]
    yaw,pitch,roll=turn[:,1],turn[:,0],a[:,2]
    # Normalize lip and eyelid measurements by observed scale.
    size=32.48/filt(-mat[:,2,3],2.65)
    left,right,sl,sr=[filt(v,2.4) for v in px[:,:4].T]
    mid=(left+right)*.5
    width=right-left
    # Derive a slow forward bend from the shirt, independent of face size.
    # The large forward reach in clip five also involves the lower spine.
    span=smooth(width,5.)
    baseline=np.median(span[:90])
    lean=.165*np.tanh((span-baseline)/33.)+.040*np.tanh((baseline-181)/18.)
    lean+=.036*smooth(pitch,4.)
    lean=np.clip(lean,-.075,.174)
    bend=np.zeros(N)
    if tag=='644dfa2d':
        # Follow the sustained approach, not the instantaneous size of
        # the face. The camera, all bones, and mesh scale stay fixed.
        close=smooth(np.clip((size-1.047)/.42,0,1),2.9)*ease((np.arange(N)-218)/10)
        bend=.595*close
        lean=lean*(1-close)+.545*close
    root=lumbar(bend)
    yaw_body=.16*np.tanh(smooth(yaw,3.8)*1.75)
    slope=np.arctan2(sl-sr,295)
    # Derive lateral rotation from independent clothing and face centres.
    # Subtract the arc already described by the head around its joint.
    eye_centre=smooth(p[:,[33,133,362,263],0].mean(1),3.0)
    swivel=R.from_rotvec(np.column_stack([lean,yaw_body,np.zeros(N)]))
    relative=(swivel.inv()*R.from_rotvec(turn)).as_rotvec()
    def chain(sway):
        torso=R.from_euler('z',sway[:,None])*swivel
        joints=[(torso*R.from_rotvec(relative*w)).as_matrix()@BASE[i] for i,w in enumerate((0,.26,.56))]
        return joints+[head]
    ref=chain(np.zeros(N))
    unrolled=forward(ref,root)[-1]+head@(EYES-PIVOT[3])
    rest_x=unrolled[:,0]+4.
    want_eye=(rest_x-(eye_centre-320.5)*.93)/393.
    want_chest=(324.-mid-74*yaw_body)/297.
    sway=smooth(.064*np.tanh((.53*want_eye+.30*want_chest+.17*slope)/.064),2.3)
    if tag=='644dfa2d':
        sway+=.054*close*ease((np.arange(N)-281)/29)
    if tag=='0470b5c9':
        sway-=(.005+.006*np.exp(-((t-342)/6.)**2))*settle
        sway+=.014*np.exp(-((t-316)/6.5)**2)-.018*np.exp(-((t-302)/6.)**2)
    rot=chain(sway)
    loc=forward(rot,root)
    # The outer arm can lift relative to a firmly planted sternum. Separate
    # shoulder elevation from the common roll, and from perspective on lean.
    shrug=[]
    arms=[]
    # Account for framing differences between recordings. Keep the
    # shoulder excursion relative to the resting line in each take.
    for sign,h,base_y in ((1,sr,324.),(-1,sl,324.)):
        neutral=.40*base_y+.60*np.percentile(h,70)
        height=neutral-h-sign*144*sway+31*lean
        elevation=.295*np.tanh(smooth(height,1.8)/34.)
        if tag=='0470b5c9':
            elevation+=(.108 if sign>0 else .145)*settle
        shrug.append(sign*elevation)
        swing=.38*elevation
        if tag=='0470b5c9' and sign<0:
            swing-=.27*settle
        arm=R.from_euler('ZXY',np.stack([sign*swing,-.60*lean,-.27*yaw_body],1))
        arms.append(arm.as_quat(canonical=True))
    motion=np.column_stack([compose(m,b) for m,b in zip(rot,loc)]+arms)
    eye=loc[-1]+head@(EYES-PIVOT[3])
    local=mv(head.transpose(0,2,1),CAM-eye)
    look=np.column_stack([np.arctan2(local[:,0],local[:,2]),np.arcsin(local[:,1]/np.linalg.norm(local,axis=1))])
    return motion,look,size,yaw,pitch,roll,np.stack(shrug,1)

def fit_corners(g, tag, p, gnm, enamel):
    # This take's measured rest-space span and per-side residuals, in mm.
    # Rows outside the wide-smile range were omitted from the calibration.
    rows=np.loadtxt(ROOT/'studio/corner_fit.csv',delimiter=',')
    rows=rows[rows[:,0]==IDS.index(tag)]
    frames=rows[:,1].astype(int)
    # Ease the width above 68 mm toward a 70 mm maximum. The reference
    # corrections below are measured after this symmetric first pass.
    excess=np.maximum(0,rows[:,2]-68)
    inward=.5*excess**2/(excess+2)
    # Keep only reliable corner travel. Oblique teeth and tongue contact
    # can briefly pull a detected lip landmark onto a neighbouring fold.
    residual=np.zeros((N,4))
    residual[frames]=np.clip(rows[:,3:],[0,-3.5,0,-3.5],[4.3,3.5,4.3,3.5])
    residual[frames]*=ease(excess/6.)[:,None]
    residual=smooth(median_filter(residual,(3,1),mode='nearest'),1.5)
    g[:,132:136]=.86*residual
    g[frames,132:136:2]+=inward[:,None]
    if tag=='ef8621c8':
        # The corners settle before the jaw opens. The tongue briefly
        # obscures the lower lip on the viewer's left during the hold.
        t=np.arange(N)
        settle=ease((t-197)/9)*(1-ease((t-214)/6))
        hold=ease((t-217)/6)*(1-ease((t-234)/7))
        g[:,132:136]+=settle[:,None]*[2.2,-1.7,1.35,-2.35]

        # During this turn 61/291 include the outer V. Measure the inset
        # to inner contact (78/308) on each side before the full grin.
        contact=p[:,[78,308],:2]-p[:,[61,291],:2]
        contact=smooth(median_filter(contact,(3,1,1),mode='nearest'),1.05)
        w=ease((t-198)/8)*ease((222-t)/2)*(1-ease((enamel-.008)/.029))
        part=w*ease(smooth(np.linalg.norm(p[:,14,:2]-p[:,13,:2],axis=1))/3.6)
        for i,side in enumerate(('l','r')):
            stretch=smooth(gnm['lip_stretcher_'+side],1.05)
            press=smooth(gnm['lip_pressor_'+side],1.05)
            g[:,57+i]+=w*(stretch-g[:,57+i])
            g[:,53+i]+=.50*part*press

        # Open at the incisors with the jaw. The full smile pose alone
        # uncovers the canines while the lips still touch at the sides.
        g[:,39]+=part*(.093-.018*ease((enamel-.003)/.008))
        g[:,123]*=1-.22*part
        g[:,124]*=1-.66*part
        g[:,47:49]*=1-.36*w[:,None]  # corner pull
        g[:,25:27]*=1-.56*w[:,None]  # dimples
        g[:,76:78]*=1-.48*w[:,None]  # upper lip
        g[:,55:57]+=.28*part[:,None]  # pucker
        g[:,49:53]+=.031*part[:,None]  # funnel

        # In this three-quarter view the far cheek must stay ahead of
        # the canine. Release the inset as the smile opens further.
        g[:,18]+=.34*w
        g[:,64]+=.30*w
        # Source pixels to the rig's inward/up axes (mm), then compensate
        # for the corner movement already produced by the pressure above.
        g[:,132:136:2]+=w[:,None]*contact[:,:,0]*[1.08,-.88]
        g[:,133:136:2]-=w[:,None]*contact[:,:,1]*[1.,1.35]
        g[:,132:136]+=part[:,None]*[0,3.15,-4.30,2.70]
        g[:,132]-=w*ease((enamel-.005)/.015)*3.9
        g[:,132:136]+=hold[:,None]*[.28,1.08,.38,-.50]


def solve(folder,tag):
    data=dict(np.load(folder/(tag+'.npz')))
    gnm=dict(np.load(folder/(tag+'-gnm.npz')))
    assert np.array_equal(gnm['indices'],np.arange(N))
    p=data['lm']
    px=np.load(folder/(tag+'-pixels.npy'))
    assert np.isfinite(p).all()
    motion,lens,size,yaw,pitch,roll,shrug=joints(p,data['mat'],px,tag)
    g=np.zeros((N,136))
    g[:,129:131]=shrug
    g[:,0]=1.
    g[:,85]=1.
    g[:,86:122]=motion
    g[:,127:129]=lens
    def channel(name,value):
        g[:,15+CHANNELS.index(name)]=sat(value)
    def score(name):
        return smooth(data[name],.78)
    def pair(name):
        return (score(name+'Right')+score(name+'Left'))*.5
    eyes=px[:,4:20].reshape(N,2,8)
    visible,ink,ix,iy,x,y,height,width=eyes.transpose(2,0,1)
    # Estimate the horizontal and vertical rotation in skull space from
    # both irises. Weight the near eye more heavily on profile.
    norm=size[:,None]
    open_width=np.clip(width/(30*norm),.2,1.3)
    h=height/norm
    blink=.60*ease((9.15-h)/7.9)
    # Partly shut lids can still expose a sliver of iris and no sclera.
    blink_score=np.stack([score('eyeBlinkRight'),score('eyeBlinkLeft')],axis=1)
    blink=np.maximum(blink,ease((.65-visible)/.58)*ease((6.1-h)/2.8))
    blink=np.where((visible<.11)&(h<4.2),1.,blink)
    blink=np.where((h>3.2)&(blink_score<.6),np.minimum(blink,.2+.90*blink_score),blink)
    # Distinguish a bilateral smile squint from a wink. When both lid
    # gaps are alike, a dark lash shadow can hide only one iris from us.
    similar=1-ease((np.abs(h[:,0]-h[:,1])-.7)/1.45)
    partial=ease((h.mean(1)-2.9)/1.55)*(1-ease((blink_score.mean(1)-.49)/.19))
    shared=np.minimum(blink.mean(1),.64*ease((9.15-h.mean(1))/7.9))
    blink+=(shared[:,None]-blink)*(.86*similar*partial)[:,None]
    blink=smooth(blink,.68)
    near=np.clip(open_width**2*(1-blink),.002,1)
    def mean(value):
        return np.sum(near*value,1)/near.sum(1)
    horizontal=mean((x/norm-[-1.28,1.53])/(12.2*np.maximum(.75,open_width)))
    vertical=mean((-y/norm-2.46)/8.5)
    # The canthi do not move around the sphere as the iris does. Account
    # for the near-side bias on yaw, and for eyelids hiding the upper iris.
    horizontal-=.055*np.sin(yaw)
    vertical+=.10*pitch
    good=np.flatnonzero((blink.min(1)<.7)&(visible.max(1)>.25))
    angles=[]
    for a in (horizontal,vertical):
        angles.append(smooth(np.interp(np.arange(N),good,a[good]),.68))
    gaze=np.column_stack(angles)
    # Manual source-frame windows for deliberate looks away from the lens.
    # Record the excursion in head coordinates. Contact is a world-space
    # fixation, so even the inward lean and any orbit retain convergence.
    windows={
        'ef8621c8':[(19,50),(105,136),(157,185),(246,277)],
        'bf702ebf':[(21,48),(70,108),(204,243),(267,291)],
        '0470b5c9':[(44,82),(110,146),(246,277)],
        'e24532e5':[(16,54),(114,131),(138,157),(176,217),(280,297)],
        '644dfa2d':[(21,35),(47,71),(125,146),(165,190)],
        '7170e7ac':[(19,41),(79,114),(285,315)]
    }
    t=np.arange(N)
    away=np.maximum.reduce([ease((t-a)/3)*ease((b-t)/3) for a,b in windows[tag]])
    # Compensation for the optical centre of the v10 cornea versus the
    # joint, in the same angular units as Rig.aim.
    gaze=smooth(gaze,.80)
    gaze[:,1]+=.06
    if tag=='bf702ebf':
        # The upper iris disappears behind the lid on both passes of
        # this fast eye roll. Anchor at visible frames either side.
        keys=np.array([[72,-.09,.12],[74,-.35,.39],[76,-.49,.47],
            [80,-.33,.46],[84,.02,.43],[92,.07,.45],[94,-.05,.52],
            [96,-.42,.47],[98,-.56,.36],[102,-.64,.24],[105,-.57,.20],
            [107,-.23,.09],[108,*gaze[108]]])
        for k in range(2):
            gaze[72:108,k]=np.interp(np.arange(72,108),keys[:,0],keys[:,k+1])
        blink[94:97]=np.maximum(blink[94:97],[[.46,.57],[.44,.55],[.34,.46]])
    # At high yaw a smile closes the near eye mainly from below. Keep
    # the iris visible through that slit instead of lifting it into the lid.
    corner=ease((np.abs(yaw)-.22)/.23)*pair('mouthSmile')
    gaze[:,1]-=.115*corner
    gaze[:,0]*=1-.16*corner
    blink*=1-.41*corner[:,None]*(1-ease((blink-.35)/.42))
    # The iris fit is unstable on the first frame out of a side blink.
    # Limit isolated one-frame excursions without delaying a held look.
    gaze=.65*gaze+.35*median_filter(gaze,size=(3,1),mode='nearest')
    aim=lens+[-.04,.022]
    gaze=aim+away[:,None]*(gaze-aim)
    g[:,11:13]=np.clip(gaze,[-.69,-.38],[.69,.62])
    g[:,13:15]=blink
    # Use the width, aperture and asymmetric lift of the vermilion border.
    # 61 and 291 describe the outer span, not the ends of the lip opening.
    horizontal=np.column_stack([np.cos(roll),-np.sin(roll)])
    vertical=np.column_stack([np.sin(roll),np.cos(roll)])
    def measure(a,b,axis):
        return np.sum((p[:,a,:2]-p[:,b,:2])*axis,1)/size
    wide=smooth(measure(291,61,horizontal)/np.maximum(.66,np.cos(yaw*.84)))
    gap=smooth(np.maximum(0,measure(14,13,vertical)),.6)
    lift=smooth((measure(13,61,vertical)+measure(13,291,vertical)+gap)*.5)
    happy=pair('mouthSmile')
    smile=sat(.46*happy+.32*sat((wide-48)/16)+.22*sat((lift-.8)/9))
    smile*=1-.6*pair('mouthFrown')
    # Blend complete studio lip and teeth poses including their nonlinear
    # correctives. The live controls add the residual jaw, purse and sneer.
    purse=ease((score('mouthPucker')-.35)/.48)*sat((51-wide)/13)
    # Smile intensity alone does not determine the amount of visible
    # enamel. Separate the lips for a toothy smile only where it is visible.
    enamel=smooth(px[:,20],.97)
    show=sat((enamel/.054)**.77)
    parted=sat((gap-1.2)/12.)
    closed_lip=1-ease((gap-.5)/2.5)
    opening=parted+(show-parted)*ease((smile-.14)/.40)*.69
    opening*=1-closed_lip
    opening*=1-.15*ease((smile-.32)/.35)*(1-ease((enamel-.016)/.025))
    opening+=.047*sat((gap-2.5)/3)*(1-ease((gap-6)/3))
    opening=smooth(opening,.57)
    laugh=opening*ease((smile-.2)/.52)
    open_neutral=opening-laugh
    closed=(1-opening)*sat(smile*.92)
    # Reserve some weight for independently fitted corners and cheeks.
    # A full-strength held smile otherwise stamps the same deep folds
    # over every degree of lip contact, especially on three-quarter turns.
    broad=sat((wide-48)/15)
    corner_load=closed*(.6+.4*broad)
    g[:,122:127]=np.column_stack([(1-opening)-.87*closed,.775*closed,laugh,open_neutral*.65,open_neutral*.35])
    g[:,122:127]*=(1-.92*purse[:,None])
    # A small smile can open the lower jaw while the upper lip still
    # covers the tooth roots. Do not equate parting with a full grin.
    part_jaw=.047*ease((gap-2.4)/5.1)*(1-ease((gap-8.)/4.5))*ease((enamel-.004)/.013)
    channel('jaw_drop',np.maximum(0,gap-12.5)*.029+part_jaw)
    channel('jaw_sideways_left',score('jawLeft')*.29)
    channel('jaw_sideways_right',score('jawRight')*.29)
    for i,(side,word) in enumerate((('r','Right'),('l','Left'))):
        def setc(k,v): channel(k+'_'+side,v)
        def s(k): return score(k+word)
        other='Right' if i else 'Left'
        asym=s('mouthSmile')-score('mouthSmile'+other)
        # Share the narrowing of a smile between both eyelids. Preserve
        # unilateral blinks and the genuinely wide-eyed expressions.
        cheek=smile*ease((10.4-h[:,i])/4.6)*(1-ease((blink[:,i]-.40)/.38))
        g[:,13+i]*=1-.43*cheek
        setc('cheek_raiser',.38*smile+.50*cheek+.37*s('cheekSquint'))
        setc('lid_tightener',(.37*s('eyeSquint')+.2*corner+.26*cheek)*(1-blink[:,i]))
        setc('upper_lid_raiser',.235+.27*s('eyeWide')+.72*sat((h[:,i]-9.1)/4.5)+.1*sat((h[:,i]-9.4)/1.9))
        setc('brow_lowerer',.42*s('browDown'))
        setc('inner_brow_raiser',.08+.72*score('browInnerUp'))
        setc('outer_brow_raiser',.07+.75*s('browOuterUp'))
        setc('nose_wrinkler',.31*s('noseSneer'))
        setc('lip_corner_puller',.17*np.maximum(0,asym)+.135*sat((lift-4)/5)*(1-.70*opening)
             +closed*(.065+.17*sat((lift-1.6)/5.7))+.096*corner_load+.052*laugh*sat((lift-5)/4))
        setc('dimpler',.12*s('mouthDimple')+.024*smile+.03*sat((wide-57)/13))
        setc('lip_corner_depressor',.26*s('mouthFrown'))
        setc('lip_pucker',.5*score('mouthPucker')+.15*score('mouthFunnel')+.45*purse)
        setc('lip_tightener',.88*purse)
        # Counter the funnel in the studio pucker to keep the lips sealed.
        for part in ('b','t'):
            g[:,15+CHANNELS.index('lip_funneler_'+side+part)]=(-.26*purse-.089*closed-.042*corner_load*closed_lip-.027*smile*(1-opening)*opening*4)
        setc('cheek_suck',.57*purse)
        setc('lip_stretcher',.37*sat((wide-55)/15)+.12*s('mouthStretch')+.12*sat((wide-46)/13)*(1-opening))
        g[:,15+CHANNELS.index('lip_stretcher_'+side)]+=.20*closed*sat((wide-49)/12)+.079*corner_load-.12*laugh-.58*purse
        setc('lip_pressor',.25*s('mouthPress')*(1-opening)+.05*purse+.12*closed)
        setc('upper_lip_raiser',.13*s('mouthUpperUp')*opening)
        setc('lower_lip_depressor',.11*s('mouthLowerDown')*opening)
        channel('lip_suck_'+side+'b',.36*score('mouthRollLower'))
    channel('mouth_left',score('mouthLeft')*.48)
    channel('mouth_right',score('mouthRight')*.48)
    channel('chin_raiser_b',score('mouthShrugLower')*.19*(1-opening))
    if tag=='0470b5c9':
        # The short pout before she opens her eyes wide is partly
        # obscured by the tilt of her chin.
        t=np.arange(N)
        pout=ease((t-201)/9)*ease((226-t)/7)*score('mouthPucker')
        for side in ('r','l'):
            for k,amount in [('lip_corner_depressor_',.46),('lip_tightener_',.45),('lip_stretcher_',-.28)]:
                g[:,15+CHANNELS.index(k+side)]+=pout*amount
        g[:,15+CHANNELS.index('chin_raiser_b')]+=.42*pout
    # GNM provides independent side motion, upper-lip exposure and cheeks.
    # The OpenXR regressor is sparse around the mouth in closed smiles.
    # Retain lip contact and timing from the measured inner lip contours.
    def xr(name):
        return smooth(gnm[name],1.05)
    lateral=xr('mouth_left')-xr('mouth_right')
    shift=ease((abs(lateral)-.06)/.28)
    for sign,side in [(1,'left'),(-1,'right')]:
        k=15+CHANNELS.index('mouth_'+side)
        g[:,k]=g[:,k]*(1-shift)+shift*sat(sign*lateral*.90)
    grin=ease((smile-.14)/.55)
    smile_lift=.5*(xr('lip_corner_puller_l')+xr('lip_corner_puller_r'))
    grin*=.60+.40*ease((smile_lift-.10)/.30)
    cheek_close=grin*(1-opening)
    partial=grin*ease((opening-.04)/.28)*(1-ease((opening-.43)/.4))
    g[:,124]+=.095*partial
    g[:,123]-=.065*partial
    g[:,123]+=.016*cheek_close
    for side in ('r','l'):
        sign=1 if side=='l' else -1
        def add(name,value):
            g[:,15+CHANNELS.index(name+'_'+side)]+=value
        def scale(name,value):
            g[:,15+CHANNELS.index(name+'_'+side)]*=value
        pull=xr('lip_corner_puller_'+side)
        side_raise=shift*sat(sign*lateral*1.6)
        add('lip_corner_puller',(.025+.075*pull)*cheek_close+.028*partial+.36*side_raise)
        add('lip_corner_depressor',.125*shift*sat(-sign*lateral*1.6))
        add('dimpler',.07*side_raise+.016*cheek_close)
        scale('lip_stretcher',1-.39*cheek_close-.42*partial)
        add('cheek_raiser',(.19+.32*xr('cheek_raiser_'+side))*grin+.12*side_raise)
        add('upper_lip_raiser',(.095+.29*xr('upper_lip_raiser_'+side))*partial+.036*laugh)
        add('upper_lid_raiser',.19*grin+.075*(1-away))
        add('lid_tightener',.146*cheek_close)
        g[:,13+(side=='l')]+=.018*cheek_close*(1-g[:,13+(side=='l')])
    g[:,23]+=.32*xr('chin_raiser_b')*cheek_close
    if tag=='bf702ebf':
        # Lower lip retreats under the upper incisors. The corners stay
        # active from the preceding smile while the chin lifts to meet it.
        bite=ease((t-163)/9)*ease((209-t)/6)
        for k,value in [(122,.08),(123,.06),(124,.69),(39,0),(23,.175),
                        (59,1.67),(61,1.67),(76,.27),(77,.27),(47,.35),(48,.35),
                        (57,.125),(58,.125),(63,.19),(64,.19),(66,0),(67,0)]:
            g[:,k]+=(value-g[:,k])*bite
    # Manual timing pass. Ranges refer to the untrimmed source frame numbers.
    # Feather both boundaries so changes stay continuous at 24 Hz and on seek.
    def window(a,b,blend=3):
        return ease((t-a)/blend)*ease((b-t)/blend)
    def target(indices,values,w):
        k=np.atleast_1d(indices)
        g[:,k]+=(np.asarray(values)-g[:,k])*w[:,None]
    def pose(values,w):
        target(list(values),list(values.values()),w)
    def blink_both(a,b):
        g[:,13:15]=np.maximum(g[:,13:15],window(a,b,1.55)[:,None])
    def look(x,y,w):
        target([11,12],[x,y],w)
    def smile_profile(w):
        # View from below foreshortens the corners and hides the upper lip.
        for j in (0,1):
            g[:,47+j]+=.22*w
            g[:,57+j]+=.15*w
        g[:,123]+=.11*w
    if tag=='ef8621c8':
        look(-.44,.05,window(23,49))
        smile_profile(window(25,49)*.6)
        blink_both(133,137)
        g[:,124]-=.09*window(160,175)
        g[:,57:59]-=.14*window(160,175)[:,None]
        g[:,39]+=.04*window(220,237)
        smile_profile(window(246,279,6))
        blink_both(269,276)
    elif tag=='bf702ebf':
        # Eye roll and the unilateral lip pull toward her left.
        g[:,11]-=.076*window(96,108)
        g[:,12]-=.083*window(92,99,2)
        g[:,57]+=.31*window(86,110)
        g[:,47]+=.16*window(87,110)
        g[:,68]+=.072*window(87,110)
        # The kiss gathers quickly, then the corners drift apart while the
        # lips are still touching. Fit the span and vertical fullness separately.
        kiss=window(108,143,3)
        gather=sat((50-wide)/17)
        # The corners start smiling before the centre has relaxed.
        gather=np.maximum(gather,.43*window(130,144,4))
        peak=sat((smooth(measure(17,0,vertical))-20)/3.5)
        # Two closed poses on Claudia's rig. Roll the upper lip out and
        # advance the lower lip with the jaw instead of pressing them flat.
        for channels,hold,attack in (
            ([21,22],.90,.95), ([23],.20,.31), ([42],.24,.22),
            ([49,51],.084,.15), ([50,52],-.321,-.262),
            ([53,54],-.21,-.29), ([55,56],1.,1.), ([57,58],-.49,-.50),
            ([60,62],-.35,-.36), ([63,64],.65,.51)):
            curve=gather*(hold+(attack-hold)*peak)
            target(channels,curve[:,None],kiss)
        look(-.44,-.15,window(201,209,2))
        pose({59:.74,60:.63,61:.74,62:.63,23:.22},window(206,221))
        look(-.1,-.28,window(263,287))
        g[:,13:15]*=1-.28*window(266,284)[:,None]
        pose({55:.5,56:.5,23:.18,53:.42,54:.42},window(339,357))
    elif tag=='0470b5c9':
        smile_profile(window(47,78,6))
        grin_up=window(112,145,5)
        smile_profile(grin_up)
        g[:,124]+=.24*grin_up
        g[:,125:127]*=1-.5*grin_up[:,None]
        g[:,39]*=1-.75*grin_up
        blink_both(142,148)
        look(.54,.14,window(242,253))
        smile_profile(window(252,272,4)*.64)
        g[:,13:15]*=1-.26*window(253,271,5)[:,None]
        g[:,124]-=.085*window(308,323)
    elif tag=='e24532e5':
        look(-.39,-.32,window(110,127,3))
        g[:,13:15]*=1-.34*window(111,123)[:,None]
        g[:,124]*=1-.2*window(90,113)
        # Second, distinct upward roll starts as the side glance ends.
        look(.38,.01,window(176,197))
        look(-.045,.535,window(196,214))
        blink_both(212,215)
        g[:,57:59]+=.16*window(198,213)[:,None]
        g[:,39]*=1-.56*window(227,245)
    elif tag=='644dfa2d':
        smile_profile(window(53,68)*.48)
        blink_both(66,70)
        look(-.25,.36,window(155,166,2))
        look(.465,-.24,window(170,186,3))
        g[:,124]+=.09*window(174,184)
        g[:,124]*=1-.27*window(209,216,2)
        close=window(230,366,9)
        g[:,11]+=.025*close
        g[:,12]+=.053*close
        g[:,39]*=1-.85*close
        g[:,124]*=1-.09*close
        g[:,57:59]+=.105*close[:,None]
    elif tag=='7170e7ac':
        smile_profile(window(82,114,5)*.8)
        g[:,13:15]*=1-.4*window(95,112,4)[:,None]
        g[:,124]+=.072*window(39,53)
        g[:,39]*=1-.88*window(227,257,6)
        g[:,124]*=1-.13*window(228,254,5)
        look(.53,.025,window(284,308))
        g[:,12]+=.032*window(310,363,5)
    if tag in ('0470b5c9','e24532e5'):
        # Short displeased pouts, with a lowered brow and protruding bottom lip.
        pout=window(206,226,4) if tag=='0470b5c9' else window(50,66,4)
        pose({45:.47,46:.47,47:0.,48:0.,55:.50,56:.50,57:.07,58:.07,
              49:.22,51:.22,50:.10,52:.10,53:.12,54:.12,63:0.,64:0.,
              23:.65,15:1.,16:1.,70:.25,71:.25,43:.27,44:.27,37:0.,38:0.,72:0.,73:0.,
              122:.32,123:0.,124:0.,125:0.,126:0.},pout)
    g[:,122:127]=sat(g[:,122:127])
    lower=[15+i for i,k in enumerate(CHANNELS) if k.startswith(
        ('lip_', 'mouth_', 'jaw_', 'cheek_', 'chin_', 'dimpler_', 'lower_lip_', 'upper_lip_'))]
    lower.extend(range(122,127))
    if tag=='0470b5c9':
        # The hand covers the mouth in the middle of a laugh. Preserve
        # both visible ends of the laugh and let the eyes keep tracking.
        w=ease(np.arange(1,13)[:,None]/13.)
        g[296:308,lower]=(1-w)*g[295,lower]+w*g[308,lower]
    camera_corrections(g, tag, size, away, smile, opening, purse)
    # Suppress single-frame corner pops, without filtering blinks or gaze.
    g[:,lower]=smooth(g[:,lower],.78)
    fit_corners(g,tag,p,gnm,enamel)
    if tag=='bf702ebf':
        # The seam stays broader than the centre of the pucker. Retain the
        # forward roll and move the corners separately as the smile returns.
        g[:,132:136:2]-=3.35*smooth(kiss*gather*ease((141-t)/10))[:,None]
        up=.55*gather+3.4*ease((t-121)/16)
        g[:,133:136:2]+=smooth(up*window(111,146,5))[:,None]
    # At the first turn the incisors appear before the smile reaches the
    # cheeks. Drive separation from the measured inner gap.
    if tag=='ef8621c8':
        w=window(139,160,5)
        part=w*ease(gap/3.3)
        g[:,123]*=1-.23*part
        g[:,124]*=1-.115*part
        g[:,39]+=part*(.103+.036*(1-ease((g[:,124]-.13)/.13)))
        g[:,47:49]*=1-.23*w[:,None]
        g[:,25:27]*=1-.36*w[:,None]
        g[:,76:78]*=1-.36*w[:,None]
        g[:,55:57]+=.115*part[:,None]
        g[:,49:53]+=.026*part[:,None]
        g[:,19:21]*=1-.23*w[:,None]
        g[:,132:136]*=1-.89*w[:,None]
    # Carry the contact points across the same hand occlusion as the lips.
    if tag=='0470b5c9':
        w=ease(np.arange(1,13)[:,None]/13.)
        g[296:308,132:136]=(1-w)*g[295,132:136]+w*g[308,132:136]
    # The broad frontal smiles follow a smaller arc above the top lip.
    # Reduce the inward displacement while keeping the two sides separate.
    if tag in ('bf702ebf','0470b5c9'):
        w=window(148,169,5) if tag=='bf702ebf' else window(276,330,7)
        g[:,19:21]*=1-.18*w[:,None]
        g[:,25:27]*=1-.3*w[:,None]
        g[:,76:78]*=1-.43*w[:,None]
        g[:,47:49]*=1-.10*w[:,None]
        g[:,132:136:2]*=1-.42*w[:,None]
        g[:,133:136:2]*=1-.63*w[:,None]
        g[:,133:136:2]+=w[:,None]
        g[:,124]*=1-.105*w
        g[:,39]+=.007*w
        g[:,123]+=.055*w
    # When a partial smile still holds the corners together, separate the
    # centre with the jaw instead of covering the lower lip with teeth.
    partial=ease((g[:,123]-.24)/.16)*ease((g[:,124]-.13)/.24)
    partial*=1-ease((enamel-.014)/.016)
    if tag=='ef8621c8':
        partial*=1-window(135,226,5)
    g[:,124]*=1-.095*partial
    g[:,39]+=.052*partial
    g[:,76:78]*=1-.14*partial[:,None]
    g[:,47:49]*=1-.12*partial[:,None]
    g[:,19:21]*=1-.10*partial[:,None]
    assert np.isfinite(g).all()
    return g

def camera_corrections(g, tag, size, away, smile, opening, purse):
    # Residuals from the first full, fixed-camera WebGPU review. These are
    # per-frame motion adjustments, baked once, never applied to the camera.
    path=ROOT/'studio/expression_fit.csv'
    rows=np.loadtxt(path,delimiter=',')
    rows=rows[rows[:,0]==IDS.index(tag)]
    t=np.arange(N)
    j=rows[:,1].astype(int)
    delta=np.zeros((N,7))
    delta[j]=rows[:,2:]/size[j,None]
    dx,dy,right,left,gap,width,lift=delta.T
    def window(a,b,k=3):
        return ease((t-a)/k)*ease((b-t)/k)
    confidence=ease((.68-g[:,13:15].mean(axis=1))/.46)
    # A blink provides no reliable iris target. Limit drift on contact,
    # but allow real saccades to go all the way to either side.
    limit=.026+.16*away
    g[:,11]+=np.clip(smooth(dx*confidence,.96)*.068,-limit,limit)
    g[:,12]-=np.clip(smooth(dy*confidence,1.3)*.039,-.013-.065*away,.013+.065*away)
    for i,err in enumerate([right,left]):
        d=np.clip(smooth(err,.95),-1.6,1.6)*(1-ease((g[:,13+i]-.45)/.42))
        g[:,13+i]=sat(g[:,13+i]-.051*d)
        g[:,75-i]=sat(g[:,75-i]+.070*d)
    # Separate the width of the smile from how high each corner moves.
    # Do not see a closed-mouth dimple as a reason to bare teeth.
    usable=np.ones(N)
    if tag=='0470b5c9':
        usable-=window(292,312,4)
    if tag=='bf702ebf':
        usable-=window(160,208,5)
    active=usable*ease((smile-.18)/.42)*(1-purse)
    width=np.clip(smooth(width*active,2.1),-4.,5.6)
    lift=np.clip(smooth(lift*active,2.1),-1.6,2.6)
    stretch=np.clip(.041*width,-.14,.20)
    pull=np.clip(.057*lift-.13*stretch,-.075,.114)
    for k in (0,1):
        g[:,57+k]+=stretch
        g[:,47+k]=sat(g[:,47+k]+pull)
        g[:,25+k]+=.052*active+.018*np.maximum(width,0.)
        g[:,19+k]+=.085*active
    diff=np.clip(smooth(gap*active,1.18),-1.8,2.6)
    g[:,124]+=.045*diff*ease(opening/.22)
    # Timing and expression notes from the numbered contact sheets.
    if tag=='ef8621c8':
        w=window(51,76,5)
        g[:,124]-=.045*w
        g[:,76:78]*=1-.6*w[:,None]
        g[:,39]+=.017*w
        g[:,13:15]*=1-.48*window(135,137,1)[:,None]
        g[:,11]+=.07*window(49,54,2)
    if tag=='bf702ebf':
        g[:,11]-=.215*window(105,108,1)
        w=window(164,205,6)
        g[:,12]-=.019*w
        g[:,74:76]+=.057*w[:,None]
        for k,v in [(124,.54),(123,.117),(23,.16),(76,.12),(77,.12),(59,1.69),(61,1.69),
                    (47,.31),(48,.31),(57,.186),(58,.186)]:
            g[:,k]+=(v-g[:,k])*w
    if tag=='0470b5c9':
        g[:,12]-=.031*window(18,44,5)
        g[:,74:76]+=.08*window(18,44,5)[:,None]
        g[:,124]+=.14*window(39,51,3)
        g[:,14]+=.117*window(195,204,3)
    if tag=='e24532e5':
        g[:,124]+=.142*window(80,94,4)
        g[:,11]-=.085*window(129,137,3)
        g[:,11]+=(-.62-g[:,11])*window(136,142,2)
        g[:,11]+=.064*window(177,196)
        g[:,39]+=.075*window(231,251,4)
    if tag=='644dfa2d':
        g[:,11]-=.198*window(124,128,2)
        g[:,12]-=.063*window(228,365,9)
        g[:,25:27]+=.05*window(230,267,7)[:,None]
    if tag=='7170e7ac':
        w=window(115,123,2.4)
        g[:,124]+=.17*w
        g[:,123]-=.065*w
        g[:,76:78]+=.055*w[:,None]
        g[:,11]+=.44*window(175,181,2)
        g[:,11]+=.037*window(285,305)
    # Keep the lateral pull from curling the lower lip into the teeth.
    # A cheek dimple is outside the lip seam, not an additional lip pull.
    press=active*(1-ease((opening-.03)/.49))
    g[:,57:59]*=1-.31*press[:,None]
    g[:,25:27]*=1-.48*press[:,None]
    g[:,53:55]*=1-.16*press[:,None]
    if tag=='644dfa2d':
        # The lower incisors are hidden at the end of the close approach.
        w=window(270,352,6)
        g[:,57:59]+=.136*w[:,None]
        g[:,47:49]+=.105*window(231,255,4)[:,None]
        g[:,53:55]+=.065*w[:,None]
    if tag=='ef8621c8':
        w=window(51,76,5)
        g[:,124]+=.068*w
        g[:,57:59]-=.076*w[:,None]
        g[:,76:78]+=.10*w[:,None]
        w=window(110,139,5)
        g[:,123]+=.188*w
        g[:,45:47]+=.086*w[:,None]
        g[:,76:78]+=.129*w[:,None]
        g[:,53:55]+=.077*w[:,None]
        g[:,125:127]*=1-.26*w[:,None]

    # Short tooth reveals and sets of the mouth at the turns. Keep their
    # timing independent of the longer cheek and chin gestures.
    if tag=='bf702ebf':
        w=window(306,314,3)
        g[:,124]+=.138*w
        g[:,76:78]+=.055*w[:,None]
        g[:,47:49]+=.042*window(290,316,5)[:,None]
    if tag=='0470b5c9':
        w=window(39,47,3)
        g[:,124]+=.070*w
        g[:,76:78]+=.065*w[:,None]
        g[:,47:49]-=.082*window(32,56,4)[:,None]
        g[:,57:59]+=.169*window(221,251,5)[:,None]
        # Preserve the small opening through the held cheek squint.
        # Let the lips relax as the laugh settles. Keep the cheek lift.
        g[:,131]=ease((t-319)/12)
        held=window(335,363,5)
        g[:,13:15]-=held[:,None]*[.033,.019]
        g[:,74:76]+=held[:,None]*[.023,.040]
    if tag=='e24532e5':
        w=window(32,54,4)+window(184,204,5)
        g[:,57:59]+=(.317*w+.135*window(59,83,4))[:,None]
        g[:,47:49]-=.092*window(62,77,4)[:,None]
        g[:,47:49]+=.066*w[:,None]
    if tag=='7170e7ac':
        w=window(66,95,5)+window(140,167,5)+window(183,207,4)
        g[:,19:21]+=.12*w[:,None]
        g[:,57:59]+=.075*w[:,None]
        g[:,57:59]-=.065*(window(193,204)+window(263,281))[:,None]
        w=window(116,124,3)
        g[:,124]+=.047*w
        g[:,76:78]+=.021*w[:,None]
        g[:,47:49]+=.058*(window(137,197,7)+window(305,339,7))[:,None]
    g[:,11:13]=np.clip(g[:,11:13],[-.743,-.4],[.743,.62])
    g[:,13:15]=sat(g[:,13:15])
    g[:,122:127]=sat(g[:,122:127])

def build(folder):
    all_takes=[solve(folder,tag) for tag in IDS]
    np.save(folder/'full-tracks.npy',np.stack(all_takes).astype('<f4'))
    starts=[0,24,24,24,24,24]
    track=[all_takes[k][starts[k]:] for k in PLAY_ORDER]
    parts=[]
    regions=[]
    for i,clip in enumerate(track):
        offset=sum(map(len,parts))
        k=PLAY_ORDER[i]
        regions.append(dict(source=IDS[k],start=starts[k],count=len(clip),offset=offset))
        parts.append(clip)
        # Keep every selected frame. Bridge in pose space with staggered
        # minimum-jerk curves so the eyes lead and the torso catches up.
        n=20 if i in (0,1,3,4) else 16
        a,b=clip[-1],track[(i+1)%len(track)][0]
        t=np.arange(1,n+1)[:,None]/(n+1)
        def ramp(v):
            v=sat(v)
            return v**3*(10+v*(-15+6*v))
        w=np.broadcast_to(ramp(t),(n,len(a))).copy()
        w[:,11:13]=ramp(t*1.65)
        w[:,86:93]=ramp((t-.05)/.95)
        w[:,107:114]=ramp(t*1.09)
        w[:,122:127]=ramp(t*1.12)
        joined=a+w*(b-a)
        parts.append(joined)
    seq=np.concatenate(parts)
    # Quaternions stay unit length through the loop. The engine normalizes
    # once again after subframe sampling.
    for index in (86,93,100,107,114,118):
        q=seq[:,index:index+4]
        assert np.min(np.sum(q*np.roll(q,1,axis=0),axis=1))>.9
        q/=np.linalg.norm(q,axis=1,keepdims=True)
    # Preserve offsets relative to the lens over the synthetic bridges.
    delta=seq[:,11:13]-seq[:,127:129]
    link_samples(seq)
    seq[:,11:13]=seq[:,127:129]+delta
    t=np.arange(len(seq))/len(seq)*2*np.pi
    seq[:,83]=0  # No independent breathing scale or shift on the tracked body
    seq[:,84]=.03*np.sin(t*27)+.013*np.sin(t*46)
    seq=seq.astype('<f4')
    prev,nxt=np.roll(seq,1,axis=0),np.roll(seq,-1,axis=0)
    u,v=seq-prev,nxt-seq
    m=np.divide(2*u*v,u+v,out=np.zeros_like(u),where=u*v>0)
    m[:,86:122]=(nxt[:,86:122]-prev[:,86:122])*.5
    p=np.roll(m,-1,axis=0)
    c=np.stack((seq,m,3*v-2*m-p,m+p-2*v),axis=-1).astype('<f4')
    assert np.isfinite(c).all()
    prior=(ROOT/'studio/idle.bin').read_bytes()
    glances=json.loads(prior[4:struct.unpack_from('<I',prior)[0]])['glances']
    duration=len(seq)/FPS
    meta=dict(version=6,glances=glances,regions=regions,clips=[dict(index=0,offset=0,width=seq.shape[1],duration=duration,count=len(seq))])
    s=json.dumps(meta,separators=(',',':')).encode()
    s+=b' '*(-len(s)%4)
    (ROOT/'studio/expressions.bin').write_bytes(struct.pack('<I',len(s)+4)+s+c.tobytes())
    (folder/'sequence.json').write_text(json.dumps(dict(regions=regions,fps=FPS,frames=len(seq),duration=duration),indent=2))
    print(len(seq),'samples',duration,'s')
    for j in (86,107):
        diff=np.linalg.norm(np.diff(seq[:,j+4:j+7],axis=0),axis=1)
        print('pivot',j,'p99 / max step',np.percentile(diff,[99,100]),'frame',diff.argmax())

if __name__=='__main__':
    build(Path(sys.argv[1]))
