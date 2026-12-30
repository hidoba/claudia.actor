// Offline spline knot selection for Claudia's two packed hair presets.
// Read the two shuffled groups of 12-byte samples after the clip. Each
// root, guide joint and tip must stay identical across both presets.
#include <algorithm>
#include <cassert>
#include <cmath>
#include <cstdio>
#include <vector>
using namespace std;

struct Vec {
 float x,y,z;
 Vec operator+(Vec a)const{return {x+a.x,y+a.y,z+a.z};}
 Vec operator-(Vec a)const{return {x-a.x,y-a.y,z-a.z};}
 Vec operator*(float f)const{return {x*f,y*f,z*f};}
 float dot(Vec a)const{return x*a.x+y*a.y+z*a.z;}
 float sq()const{return dot(*this);}
 float len()const{return sqrtf(sq());}
 Vec norm()const{return *this*(1.f/max(.00001f,len()));}
};
struct Pt {
 short x,y,z;
 unsigned char w,seed;
 signed char tx,ty,tz;
 unsigned char k;
 Vec p()const{return Vec{float(x),float(y),float(z)}*(1.f/128);}
 Vec t()const{return Vec{float(tx),float(ty),float(tz)}.norm();}
};
static_assert(sizeof(Pt)==12);
// Divide each half into a fixed number of segments. Preserve guide samples, penalize position, slope and width errors.
void fit(Pt* src,int n,Pt* dst,int m,float weight){
 Vec pos[150],tan[150];
 for(int i=0;i<n;++i){pos[i]=src[i].p();tan[i]=src[i].t();}
 for(int half=0;half<2;++half){
  const int a=half?n/2:0,b=half?n-1:n/2,h=m/2;
  float cost[76][76],dp[76][76];int prev[76][76];
  int limit=n>50?19:10;
  for(int j=a+1;j<=b;j++)for(int i=max(a,j-limit);i<j;i++){
   float e=0;
   for(int k=i+1;k<j;k++){
    float s=float(k-i)/(j-i);
    float dw=src[k].w-((1-s)*src[i].w+s*src[j].w);
    e+=(pos[k]-pos[i]-(pos[j]-pos[i])*s).sq()+weight*(tan[k]-tan[i]-(tan[j]-tan[i])*s).sq()+.008f*dw*dw;
   }
   cost[j-a][i-a]=e;
  }
  for(int j=0;j<=b-a;j++)dp[0][j]=j?1e20f:0;
  for(int l=1;l<=h;l++)for(int j=l;j<=b-a-h+l;j++){
   float best=1e20f;int ii=-1;
   for(int i=max(l-1,j-limit);i<j;i++){
    float v=cost[j][i]+dp[l-1][i];if(v<best){best=v;ii=i;}
   }
   dp[l][j]=best;prev[l][j]=ii;
  }
  int j=b-a;
  for(int l=h;l>=0;l--){assert(j>=0);Pt p=src[a+j];p.k=a+j;dst[half*h+l]=p;if(l)j=prev[l][j];}
 }
}
Pt point(Vec x,Vec t,float w,int seed,int k){
 x=x*128;t=t.norm()*127;
 return {short(lroundf(x.x)),short(lroundf(x.y)),short(lroundf(x.z)),(unsigned char)clamp(lroundf(w),1l,255l),(unsigned char)seed,(signed char)lroundf(t.x),(signed char)lroundf(t.y),(signed char)lroundf(t.z),(unsigned char)k};
}
// Least squares ribbon approximation at fixed knot indices. Keep all 3 guide samples exact.
void relax(Pt* src,Pt* out,int m){
 for(int pass=0;pass<5;pass++)for(int l=1;l<m-1;l++){
  if(l==m/2)continue;
  auto a=out[l-1],p=out[l],b=out[l+1];
  float sum=.25f;Vec x=p.p()*sum,t=p.t()*sum;float w=p.w*sum;
  for(int i=a.k+1;i<b.k;i++){
   Pt q=i<p.k?a:b;float u=float(i-q.k)/(p.k-q.k);
   sum+=u*u;x=x+(src[i].p()-q.p()*(1-u))*u;t=t+(src[i].t()-q.t()*(1-u))*u;w+=(src[i].w-q.w*(1-u))*u;
  }
  out[l]=point(x*(1/sum),t,w/sum,p.seed,p.k);
 }
}

int main() {
    for (int group = 0; group < 2; ++group) {
        const int rows = group ? 7725 : 91461;
        const int n = group ? 150 : 39;
        vector<Pt> original(rows * n);
        if (fread(original.data(), sizeof(Pt), original.size(), stdin) != original.size()) return 1;
        for (int m : {group ? 41 : 19, group ? 29 : 13}) {
            vector<Pt> knots(rows * m);
            #pragma omp parallel for
            for (int i = 0; i < rows; ++i) {
                Pt *src = original.data() + i*n, *dst = knots.data() + i*m;
                fit(src, n, dst, m, 20.f);
                relax(src, dst, m);
            }
            if (fwrite(knots.data(), sizeof(Pt), knots.size(), stdout) != knots.size()) return 1;
        }
    }
    return fgetc(stdin) == EOF && !ferror(stdin) ? 0 : 1;
}
