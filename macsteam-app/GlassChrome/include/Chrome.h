#pragma once
#include <CoreGraphics/CoreGraphics.h>
#ifdef __cplusplus
extern "C" {
#endif
typedef struct MSChrome MSChrome;
typedef struct {
    float width, height, scale, sidebar, heroY, heroH, tabsX, sourceX, searchX, addX, panelWidth, toggleX, themeX, groupWidth, reveal, backdropH;
    float accentR, accentG, accentB, cloudTabsX, cloudTabsW;
    int page, cloud, cloudTab, count, dark, active, fullscreen, apps, store, provider, reduceMotion, arrows, shortcuts, showHint;
} MSLayout;
MSChrome *msCreate(void *layer);
void msDestroy(MSChrome *);
void msReleaseScratch(MSChrome *);
void msDraw(MSChrome *, MSLayout, CGContextRef updatedBackdrop, CGImageRef icon, const char *version, float dt);
int msInput(MSChrome *, int type, float x, float y);
int msSearchInk(MSChrome *);
int msMoving(MSChrome *);
CGRect msSidebarRow(MSChrome *,int row);
typedef struct {
    float w,h,scale,x,y,progress,ax,ay,aw,ah,dt,red,green,blue;
    int kind,dark,enabled,reduceMotion,primary,destructive;
} MSWidget;
void msChoice(MSChrome *, int id, const char *title);
float msControlEvent(MSChrome *,int kind,int type,float x,float y,int key);
const char *msMenuLabel(MSChrome *,int id);
int msMenuOpen(MSChrome *);
int msWidgetMoving(MSChrome *, int kind);
void msWidget(MSChrome *, MSWidget, const char *title, CGImageRef backdrop);

#ifdef __cplusplus
}
#endif
