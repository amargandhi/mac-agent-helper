#!/usr/bin/env python3
"""Draws the icons that are ours: the agent, the VPN tunnel, the hard disk, the four menu bar faces and the app icon. Every other icon is Apple's.
Each symbol has three weights with matching points, so macOS makes the other weights and sizes itself. The numbers were measured from SF Symbols
'terminal' and 'circle' at 100 points, small scale: a line is 2.2 light, 7.0 regular and 14.2 black. Run from the project: python3 packaging/icons/draw.py"""
import os,json
W={'Ultralight':(559.7,2.2,88.5,68.0),'Regular':(1449.8,7.0,90.6,72.0),'Black':(2933.4,14.2,92.6,77.1)}   # column, line, width and height of Apple's 'terminal'
MID=35.23   # half the height of a capital: what Apple centres an icon on
def rrect(x,y,w,h,rt,rb,ccw=False):
    """A rectangle with Apple-like corners: the curve starts early and eases in. rt top corners, rb bottom ones."""
    def c(r): return 1.28*r,(2.343-1.28)/3*r
    (a,k),(b,m)=c(rt),c(rb); X,Y=x+w,y+h
    if not ccw: return [('M',x+a,y),('L',X-a,y),('C',X-k,y,X,y+k,X,y+a),('L',X,Y-b),('C',X,Y-m,X-m,Y,X-b,Y),('L',x+b,Y),('C',x+m,Y,x,Y-m,x,Y-b),('L',x,y+a),('C',x,y+k,x+k,y,x+a,y),('Z',)]
    return [('M',x+a,y),('C',x+k,y,x,y+k,x,y+a),('L',x,Y-b),('C',x,Y-m,x+m,Y,x+b,Y),('L',X-b,Y),('C',X-m,Y,X,Y-m,X,Y-b),('L',X,y+a),('C',X,y+k,X-k,y,X-a,y),('L',x+a,y),('Z',)]
K=.5522847
def capsule(cx,y0,y1,ra,rb=None):
    """An upright pill from y0 to y1. rb is a different radius at the foot, as in Apple's exclamation mark."""
    rb=ra if rb is None else rb; a,b=y0+ra,y1-rb
    return [('M',cx-ra,a),('C',cx-ra,a-K*ra,cx-K*ra,y0,cx,y0),('C',cx+K*ra,y0,cx+ra,a-K*ra,cx+ra,a),('L',cx+rb,b),('C',cx+rb,b+K*rb,cx+K*rb,y1,cx,y1),('C',cx-K*rb,y1,cx-rb,b+K*rb,cx-rb,b),('L',cx-ra,a),('Z',)]
def disc(cx,cy,r): return capsule(cx,cy-r,cy+r,r)
def flat(x0,x1,y,r):
    return [('M',x0+r,y-r),('L',x1-r,y-r),('C',x1-r+K*r,y-r,x1,y-K*r,x1,y),('C',x1,y+K*r,x1-r+K*r,y+r,x1-r,y+r),('L',x0+r,y+r),('C',x0+r-K*r,y+r,x0,y+K*r,x0,y),('C',x0,y-K*r,x0+r-K*r,y-r,x0+r,y-r),('Z',)]
def arch(cx,top,foot,w,t):
    """A tunnel: two legs and a round roof, one line wide, with round ends."""
    R=w/2; r=R-t; e=t/2; s=top+R; f=foot-e
    return [('M',cx-R,s),('C',cx-R,s-K*R,cx-K*R,top,cx,top),('C',cx+K*R,top,cx+R,s-K*R,cx+R,s),('L',cx+R,f),('C',cx+R,f+K*e,cx+R-e+K*e,foot,cx+R-e,foot),('C',cx+R-e-K*e,foot,cx+r,f+K*e,cx+r,f),
      ('L',cx+r,s),('C',cx+r,s-K*r,cx+K*r,top+t,cx,top+t),('C',cx-K*r,top+t,cx-r,s-K*r,cx-r,s),('L',cx-r,f),('C',cx-r,f+K*e,cx-R+e+K*e,foot,cx-R+e,foot),('C',cx-R+e-K*e,foot,cx-R,f+K*e,cx-R,f),('L',cx-R,s),('Z',)]
def bold(k,light,black): # a size at this weight, between light and black
    t={'Ultralight':0,'Regular':.4,'Black':1}[k]; return light+(black-light)*t
def face(k,t,w,h,rt,rb,base=False):
    x,y=-w/2,-MID-h/2; ew,eh,gap=bold(k,3.6,11.5),bold(k,17,23),bold(k,27,34)
    if base: b=t+bold(k,5.2,4.4); y-=b/2; h2=h
    out=rrect(x,y,w,h,rt,rb)+rrect(x+t,y+t,w-2*t,h-2*t,max(rt-t*.8,2),max(rb-t*.8,2),True)
    for s in (-1,1): out+=capsule(s*gap/2,y+h/2-eh/2,y+h/2+eh/2,ew/2)
    if base: out+=flat(-w/2-7,w/2+7,y+h+bold(k,5.2,4.4)+t/2,t/2)
    return out,w+(14 if base else 0)
def hole(p):
    """The same shape drawn the other way round, so it is cut out of what is under it."""
    ends=[]; q=None
    for c in p:
        if c[0]!='Z': q=c[-2:]; ends.append(q)
    o=[('M',)+tuple(ends[-1])]
    for i in range(len(ends)-1,0,-1):
        c=[x for x in p if x[0]!='Z'][i]; o.append(('C',c[3],c[4],c[1],c[2])+tuple(ends[i-1]) if c[0]=='C' else ('L',)+tuple(ends[i-1]))
    return o+[('Z',)]
def mark(k,t,kind):
    """The menu bar face: the lid of a MacBook on its base. The same corners, eyes and line as the agent's icon."""
    w,h,bw=bold(k,77,81),bold(k,54,58),bold(k,91,97); gap=bold(k,6.4,5.6); all_=h+gap+t; x,y=-w/2,-MID-all_/2; rt,rb=bold(k,16.5,19),bold(k,11.5,13.5)
    foot=flat(-bw/2,bw/2,y+h+gap+t/2,t/2); eye=bold(k,5.4,11); eh=bold(k,14,19); d=bold(k,28,31); mid=y+h/2
    eyes=[capsule(s*d/2,mid-eh/2,mid+eh/2,eye/2) for s in (-1,1)]; inside=rrect(x+t,y+t,w-2*t,h-2*t,max(rt-t*.8,2),max(rb-t*.8,2),True)
    if kind=='idle': return rrect(x,y,w,h,rt,rb)+inside+eyes[0]+eyes[1]+foot,bw
    if kind=='unknown': return rrect(x,y,w,h,rt,rb)+inside+flat(-bold(k,11,14),bold(k,11,14),mid,t/2)+foot,bw
    if kind=="working": eyes=[capsule(s*d/2,mid-bold(k,15.5,20)/2,mid+bold(k,15.5,20)/2,bold(k,6.4,11.6)/2) for s in (-1,1)]
    if kind=="working": return rrect(x,y,w,h,rt,rb)+hole(eyes[0])+hole(eyes[1])+foot,bw
    a,r=bold(k,4.6,6.6),bold(k,4.8,6.8); return rrect(x,y,w,h,rt,rb)+hole(capsule(0,mid-bold(k,18,20),mid+bold(k,5,5),a,a*.78))+hole(disc(0,mid+bold(k,13.4,14.6),r))+foot,bw
def tunnel(k,t,kind):
    w,h=bold(k,73,82),bold(k,71,79); top=-MID-h/2; foot=top+h; o=arch(0,top,foot,w,t)
    if kind=='on': o+=disc(0,foot-bold(k,13,15.5)-bold(k,3,0),bold(k,10.5,14.5))
    if kind=='problem': r=bold(k,2.6,6.6); d=bold(k,3.4,7.6); o+=capsule(0,top+t+bold(k,15,9),foot-2*d-bold(k,8,5.5),r*1.12,r*.82)+disc(0,foot-d-bold(k,1.5,0),d)
    return o,w
def corners(points,ccw=False):
    """A shape with straight sides and round corners. points: (x, y, radius), clockwise."""
    import math
    o=[]; n=len(points)
    for i,(x,y,r) in enumerate(points):
        ax,ay,_=points[i-1]; bx,by,_=points[(i+1)%n]; ua=math.hypot(ax-x,ay-y); ub=math.hypot(bx-x,by-y)
        a,b=((ax-x)/ua,(ay-y)/ua),((bx-x)/ub,(by-y)/ub); turn=math.pi-math.acos(max(-1,min(1,a[0]*b[0]+a[1]*b[1]))); l=r*math.tan(turn/2); h=l-4/3*math.tan(turn/4)*r
        o+=[('L' if o else 'M',x+a[0]*l,y+a[1]*l),('C',x+a[0]*h,y+a[1]*h,x+b[0]*h,y+b[1]*h,x+b[0]*l,y+b[1]*l)]
    o+=[('L',)+o[0][1:],('Z',)]
    return hole(o) if ccw else o
def oval(cx,cy,rx,ry): return [(c[0],)+tuple(v if i%2==0 else cy+(v-cy)*ry/rx for i,v in enumerate(c[1:])) for c in disc(cx,cy,rx)]
def harddisk(k):
    """Apple's 'externaldrive', measured at each weight, made taller and with the disk seen on top."""
    # top, half width there, half width where the side ends, where it ends, bottom, front line top and foot, inner top, its half widths, front radius, inner radius, dot
    T,a,S,y1,B,l0,l1,it,ia,ib,R,r,dx,dr,q={'Ultralight':(-65.2,22.9,43.2,-23.4,-6.6,-31.7,-29.5,-63.0,21.4,36.0,12.5,10.3,27.85,4.35,9),
      'Regular':(-67.6,28.0,46.1,-23.2,-3.1,-37.4,-30.3,-60.6,23.6,32.6,17.2,10.1,26.9,4.9,11),'Black':(-70.6,29.6,50.7,-25.4,2.4,-40.4,-26.6,-62.4,18.8,32.6,21.4,7.4,27.8,5.9,12)}[k]
    E=15; T-=E; it-=E; d=-MID-(T+B)/2
    side=lambda y: a+(S-a)*(y-T)/(y1-T)-{'Ultralight':2.5,'Regular':7.7,'Black':13}[k]; ia,ib=side(it),side(l0)   # the same line all the way down
    f=lambda ps: [(x,y+d,z) for x,y,z in ps]
    mid=(it+l0)/2+d
    o=corners(f([(-a,T,q),(a,T,q),(S,y1,R),(S,B,R),(-S,B,R),(-S,y1,R)]))+corners(f([(-ia,it,max(q-6,3)),(ia,it,max(q-6,3)),(ib,l0,1.6),(-ib,l0,1.6)]),True)
    cy=(l1+(B-(l0-l1)*-1))/2+d; o+=hole(flat(-(S-(R-r)),S-(R-r),cy,r))+disc(dx,cy,dr)
    m=bold(k,2.2,6.2); rx,ry=bold(k,17.5,17),bold(k,10.4,11); o+=oval(0,mid,rx,ry)+hole(oval(0,mid,rx-m*1.1,ry-m*.85))+oval(0,mid,bold(k,3.2,4.0),bold(k,1.9,2.3))
    return o,2*S
def icons(k):
    _,t,w,h=W[k]
    return {'part-agents':face(k,t,w,h,bold(k,19,23),bold(k,14,18)),'drive-hdd':harddisk(k),**{'mark-'+m:mark(k,t,m) for m in ('working','idle','attention','unknown')},'part-vpn':tunnel(k,t,'on'),'part-vpn-off':tunnel(k,t,'off'),'part-vpn-problem':tunnel(k,t,'problem')}
def svg(name):
    o=['<?xml version="1.0" encoding="UTF-8"?>','<svg version="1.1" xmlns="http://www.w3.org/2000/svg" width="3300" height="2200">',' <g id="Notes">','  <rect id="artboard" x="0" y="0" width="3300" height="2200" style="fill:white;opacity:1"/>',
       '  <text id="template-version" style="stroke:none;fill:black;font-family:sans-serif;font-size:13;text-anchor:end;" transform="matrix(1 0 0 1 3036 1933)">Template v.3.0</text>',f'  <text id="descriptive-name" style="stroke:none;fill:black;font-family:sans-serif;font-size:13;text-anchor:end;" transform="matrix(1 0 0 1 3036 1969)">{name}</text>',' </g>',' <g id="Guides">']
    for s,b in (('S',696),('M',1126),('L',1556)):
        for n,y in (('Baseline',b),('Capline',b-70.459)): o.append(f'  <line id="{n}-{s}" style="fill:none;stroke:#27AAE1;opacity:1;stroke-width:0.5;" x1="263" x2="3036" y1="{y}" y2="{y}"/>')
    g=[]
    for k in W:
        p,w=icons(k)[name]; X=W[k][0]; m=w/2+10
        for side,x in (('left',X-m),('right',X+m)): o.append(f'  <line id="{side}-margin-{k}-S" style="fill:none;stroke:#00AEEF;stroke-width:0.5;opacity:1.0;" x1="{x:.3f}" x2="{x:.3f}" y1="600.785" y2="720.121"/>')
        d=' '.join(c[0]+' '.join(f'{v+(X if i%2==0 else 696):.3f}' for i,v in enumerate(c[1:])) for c in p)
        g+=[f'  <g id="{k}-S">',f'   <path class="monochrome-0 multicolor-0:tintColor hierarchical-0:primary" d="{d}"/>','  </g>']
    return '\n'.join(o+[' </g>',' <g id="Symbols">']+g[::1]+[' </g>','</svg>',''])
def appicon(folder):
    """The four flat pieces of the app icon, the menu bar face on Apple's 1024 square. Icon Composer makes the glass, light and shadow."""
    S=8.45; w,h,bw,t,gap=77*S,54*S,92*S,56,52; X=512-w/2; Y=512-(h+gap+t)/2-4; rt,rb=17.5*S,12.3*S; mid=Y+h/2+4; d=28.6*S; f=22
    P={'1-Base':flat(512-bw/2,512+bw/2,Y+h+gap+t/2,t/2),'2-Lid':rrect(X,Y,w,h,rt,rb),'3-Glass':rrect(X+f,Y+f,w-2*f,h-2*f,rt-f*.8,rb-f*.8),'4-Eyes':capsule(512-d/2,mid-68,mid+68,32)+capsule(512+d/2,mid-68,mid+68,32)}
    for n,p in P.items(): open(f'{folder}/{n}.svg','w').write('<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024"><path d="'+''.join(c[0]+' '.join(f'{v:.3f}' for v in c[1:]) for c in p)+'"/></svg>\n')
if __name__=='__main__':
    here=os.path.dirname(os.path.abspath(__file__)); c=os.path.join(here,'../Symbols.xcassets')
    for n in icons('Regular'):
        d=f'{c}/{n}.symbolset'; os.makedirs(d,exist_ok=True); open(f'{d}/{n}.svg','w').write(svg(n))
        with open(d+'/Contents.json','w') as f: json.dump({'info':{'author':'xcode','version':1},'properties':{'symbol-rendering-intent':'template'},'symbols':[{'filename':n+'.svg','idiom':'universal'}]},f,indent=1); f.write('\n')
    appicon(os.path.join(here,'Helper.icon/Assets'))
