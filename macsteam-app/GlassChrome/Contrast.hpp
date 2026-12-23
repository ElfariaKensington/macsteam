#pragma once
#include "image.hpp"
#include <array>

namespace macsteam {
// Read the same top-down pixels as the glass. Hysteresis keeps the ink stable
// near the contrast crossover as a poster moves under the toolbar.
struct Contrast {
    bool light=false, initialized=false, busy=false;
    void sample(const lg::Image &image,float cx,float cy,float span,bool fallback,float scale=1.f,float whiteTint=0.f) {
        auto pixels=image.pixels();
        float sum=0;
        int n=0, bright=0, dark=0;
        const float sc=scale>0.f?scale:1.f;
        const float wt=whiteTint>0.f?(whiteTint<1.f?whiteTint:1.f):0.f;
        const int step=std::max(1,int(std::round(2.f*sc)));
        const int ry=int(std::round(6.f*sc));
        const int cyPx=int(std::round(cy*sc));
        const int x0=int(std::round((cx-span/2.f)*sc));
        const int x1=int(std::round((cx+span/2.f)*sc));
        for(int y=cyPx-ry;y<=cyPx+ry;y+=step){
            if(y<0 || y>=image.height())continue;
            for(int x=x0;x<=x1;x+=step){
                if(x<0 || x>=image.width() || pixels.empty())continue;
                auto p=pixels.data()+4*(y*image.width()+x);
                float luma=(.2126f*p[0]+.7152f*p[1]+.0722f*p[2])/255;
                luma=luma*(1.f-wt)+wt;
                sum+=luma;
                bright+=luma>.61f;
                dark+=luma<.37f;
                ++n;
            }
        }
        float threshold=initialized?(light?.55f:.43f):.49f;
        light=n?sum/n<threshold:fallback;
        busy=n && ((light?bright:dark)*12>n || (sum/n>.35f && sum/n<.66f));
        initialized=n>0;
    }
};
}
