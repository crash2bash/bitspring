#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
static pid_t hostpid;static NSString *mode,*str; static int target,seen=0;
static id get(AXUIElementRef e,NSString*k){CFTypeRef v=NULL;AXUIElementCopyAttributeValue(e,(__bridge CFStringRef)k,&v);return CFBridgingRelease(v);}
static NSString *clean(id o){if(!o)return @"";NSString*s=[[o description]stringByReplacingOccurrencesOfString:@"\n" withString:@" "];return s.length>180?[s substringToIndex:180]:s;}
static void walk(AXUIElementRef e,int depth){
 if(depth>42||seen>1700)return;
 int i=seen++;id role=get(e,@"AXRole"),title=get(e,@"AXTitle"),desc=get(e,@"AXDescription"),val=get(e,@"AXValue"),help=get(e,@"AXHelp");
 if([mode isEqual:@"dump"])printf("%d %*s%s | %s | %s | %s | %s\n",i,depth,"",clean(role).UTF8String,clean(title).UTF8String,clean(desc).UTF8String,clean(val).UTF8String,clean(help).UTF8String);
 if([mode isEqual:@"path"] && [role isEqual:@"AXTextField"] && [val isKindOfClass:NSString.class]&&[val hasPrefix:@"/"]){printf("path-before=%s set=%d ",[val UTF8String],AXUIElementSetAttributeValue(e,kAXValueAttribute,(__bridge CFStringRef)str));printf("after=%s\n",[get(e,@"AXValue") UTF8String]);}
 if(i==target){if([mode isEqual:@"hover"]){CGPoint pos=CGPointZero;CGSize size=CGSizeZero;id a=get(e,@"AXPosition"),b=get(e,@"AXSize");if(a&&b){AXValueGetValue((__bridge AXValueRef)a,kAXValueCGPointType,&pos);AXValueGetValue((__bridge AXValueRef)b,kAXValueCGSizeType,&size);CGPoint center=CGPointMake(pos.x+size.width/2,pos.y+size.height/2);CGEventRef event=CGEventCreateMouseEvent(NULL,kCGEventMouseMoved,center,kCGMouseButtonLeft);CGEventPostToPid(hostpid,event);CFRelease(event);printf("hovered=%g,%g\n",center.x,center.y);}} if([mode isEqual:@"owner"]){pid_t owner=0;AXUIElementGetPid(e,&owner);printf("owner=%d\n",owner);}if([mode isEqual:@"press"])printf("press=%d\n",AXUIElementPerformAction(e,kAXPressAction));if([mode isEqual:@"confirm"])printf("confirm=%d\n",AXUIElementPerformAction(e,kAXConfirmAction));if([mode isEqual:@"focus"])printf("focus=%d\n",AXUIElementSetAttributeValue(e,kAXFocusedAttribute,kCFBooleanTrue));if([mode isEqual:@"set"]){printf("set=%d\n",AXUIElementSetAttributeValue(e,kAXValueAttribute,(__bridge CFStringRef)str));}if([mode isEqual:@"inc"])printf("inc=%d\n",AXUIElementPerformAction(e,kAXIncrementAction));}
 for(id c in get(e,@"AXChildren"))walk((__bridge AXUIElementRef)c,depth+1);
}
int main(int argc,char **argv){@autoreleasepool{if(argc<3)return 2;pid_t pid=atoi(argv[1]);hostpid=pid;AXUIElementRef app=AXUIElementCreateApplication(pid);mode=@(argv[2]);target=argc>3?atoi(argv[3]):-1;str=argc>4?@(argv[4]):@"";
if([mode isEqual:@"activate"]){NSRunningApplication*targetApp=[NSRunningApplication runningApplicationWithProcessIdentifier:pid];printf("active=%d\n",[targetApp activateWithOptions:NSApplicationActivateIgnoringOtherApps]);return 0;}
if([mode isEqual:@"quit"]){return ![[NSRunningApplication runningApplicationWithProcessIdentifier:pid]terminate];}
if([mode isEqual:@"key"]){CGKeyCode code=target;CGEventFlags flags=(CGEventFlags)str.longLongValue;for(NSNumber*k in @[@YES,@NO]){CGEventRef e=CGEventCreateKeyboardEvent(NULL,code,k.boolValue);CGEventSetFlags(e,flags);CGEventPostToPid(pid,e);CFRelease(e);}return 0;}
id menu=get(app,@"AXMenuBar"); if(menu)walk((__bridge AXUIElementRef)menu,0);}}
