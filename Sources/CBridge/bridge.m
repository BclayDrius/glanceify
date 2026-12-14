#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import "CBridge.h"

extern int coalition_info_resource_usage(uint64_t cid, void *cru, size_t sz) __attribute__((weak_import));
extern pid_t responsibility_get_pid_responsible_for_pid(pid_t pid) __attribute__((weak_import));

bool gfy_has_coalitions(void) {
    return &coalition_info_resource_usage != NULL;
}

int gfy_coalition_usage(uint64_t coalition_id, uint64_t *words) {
    if (&coalition_info_resource_usage == NULL) return -1;
    return coalition_info_resource_usage(coalition_id, words, GFY_COALITION_WORDS * sizeof(uint64_t));
}

pid_t gfy_responsible_pid(pid_t pid) {
    if (&responsibility_get_pid_responsible_for_pid == NULL) return -1;
    return responsibility_get_pid_responsible_for_pid(pid);
}

// MARK: - NetworkStatistics

typedef void *NStatManagerRef;
typedef void *NStatSourceRef;

static NStatManagerRef (*sCreate)(CFAllocatorRef, dispatch_queue_t, void (^)(NStatSourceRef, void *));
static void (*sAddAllTCP)(NStatManagerRef);
static void (*sAddAllUDP)(NStatManagerRef);
static void (*sQueryCounts)(NStatManagerRef, void (^)(void));
static void (*sQueryDescriptions)(NStatManagerRef, void (^)(void));
static void (*sSetCountsBlock)(NStatSourceRef, void (^)(CFDictionaryRef));
static void (*sSetDescriptionBlock)(NStatSourceRef, void (^)(CFDictionaryRef));
static void (*sSetRemovedBlock)(NStatSourceRef, void (^)(void));
static NSString *sKeyPID, *sKeyEPID, *sKeyRx, *sKeyTx;

@interface GFYNetSource : NSObject
@property (nonatomic) int pid;       // 0 until the description arrives
@property (nonatomic) uint64_t rx;
@property (nonatomic) uint64_t tx;
@end
@implementation GFYNetSource
@end

static dispatch_queue_t sQueue;
static NStatManagerRef sManager;
static NSMutableDictionary<NSValue *, GFYNetSource *> *sSources;
static NSMutableDictionary<NSNumber *, GFYNetSource *> *sClosed; // pid -> accumulated rx/tx of ended sockets
static int sUndescribed;

static void *symbol(void *handle, const char *name) { return dlsym(handle, name); }

static NSString *stringConstant(void *handle, const char *name) {
    CFStringRef *pointer = dlsym(handle, name);
    return (pointer && *pointer) ? (__bridge NSString *)*pointer : nil;
}

bool gfy_net_start(void) {
    static bool started = false, ok = false;
    if (started) return ok;
    started = true;
    void *handle = dlopen("/System/Library/PrivateFrameworks/NetworkStatistics.framework/NetworkStatistics", RTLD_LAZY);
    if (!handle) return false;
    sCreate = symbol(handle, "NStatManagerCreate");
    sAddAllTCP = symbol(handle, "NStatManagerAddAllTCP");
    sAddAllUDP = symbol(handle, "NStatManagerAddAllUDP");
    sQueryCounts = symbol(handle, "NStatManagerQueryAllSources");
    sQueryDescriptions = symbol(handle, "NStatManagerQueryAllSourcesDescriptions");
    sSetCountsBlock = symbol(handle, "NStatSourceSetCountsBlock");
    sSetDescriptionBlock = symbol(handle, "NStatSourceSetDescriptionBlock");
    sSetRemovedBlock = symbol(handle, "NStatSourceSetRemovedBlock");
    sKeyPID = stringConstant(handle, "kNStatSrcKeyPID");
    sKeyEPID = stringConstant(handle, "kNStatSrcKeyEPID");
    sKeyRx = stringConstant(handle, "kNStatSrcKeyRxBytes");
    sKeyTx = stringConstant(handle, "kNStatSrcKeyTxBytes");
    if (!sCreate || !sAddAllTCP || !sAddAllUDP || !sQueryCounts || !sQueryDescriptions || !sSetCountsBlock ||
        !sSetDescriptionBlock || !sSetRemovedBlock || !sKeyPID || !sKeyRx || !sKeyTx) {
        return false;
    }
    sQueue = dispatch_queue_create("app.glanceify.Glanceify.nstat", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
    sSources = [NSMutableDictionary dictionary];
    sClosed = [NSMutableDictionary dictionary];
    sManager = sCreate(kCFAllocatorDefault, sQueue, ^(NStatSourceRef source, void *unused) {
        NSValue *key = [NSValue valueWithPointer:source];
        GFYNetSource *entry = [GFYNetSource new];
        sSources[key] = entry;
        sUndescribed += 1;
        sSetDescriptionBlock(source, ^(CFDictionaryRef description) {
            NSDictionary *info = (__bridge NSDictionary *)description;
            int pid = [info[sKeyPID] intValue];
            int effective = sKeyEPID ? [info[sKeyEPID] intValue] : 0;
            if (entry.pid == 0 && (pid != 0 || effective != 0)) sUndescribed -= 1;
            entry.pid = effective > 0 ? effective : pid;
        });
        sSetCountsBlock(source, ^(CFDictionaryRef counts) {
            NSDictionary *info = (__bridge NSDictionary *)counts;
            entry.rx = [info[sKeyRx] unsignedLongLongValue];
            entry.tx = [info[sKeyTx] unsignedLongLongValue];
        });
        sSetRemovedBlock(source, ^{
            if (entry.pid == 0) {
                sUndescribed -= 1;
            } else {
                NSNumber *pidKey = @(entry.pid);
                GFYNetSource *totals = sClosed[pidKey];
                if (!totals) {
                    totals = [GFYNetSource new];
                    totals.pid = entry.pid;
                    sClosed[pidKey] = totals;
                }
                totals.rx += entry.rx;
                totals.tx += entry.tx;
            }
            [sSources removeObjectForKey:key];
        });
    });
    if (!sManager) return false;
    dispatch_sync(sQueue, ^{
        sAddAllTCP(sManager);
        sAddAllUDP(sManager);
    });
    ok = true;
    return true;
}

void gfy_net_refresh(void) {
    if (!sManager) return;
    dispatch_async(sQueue, ^{
        if (sUndescribed > 0) sQueryDescriptions(sManager, ^{});
        sQueryCounts(sManager, ^{});
    });
}

CFDictionaryRef gfy_net_totals(void) {
    NSMutableDictionary<NSNumber *, NSArray<NSNumber *> *> *result = [NSMutableDictionary dictionary];
    if (!sManager) return (__bridge_retained CFDictionaryRef)result;
    dispatch_sync(sQueue, ^{
        typedef struct {
            int pid;
            uint64_t rx;
            uint64_t tx;
        } GFYNetAgg;
        NSUInteger capacity = sClosed.count + sSources.count;
        GFYNetAgg *agg = capacity > 0 ? (GFYNetAgg *)calloc(capacity, sizeof(GFYNetAgg)) : NULL;
        NSUInteger aggCount = 0;
        if (agg) {
            NSMutableDictionary<NSNumber *, NSNumber *> *indexByPid = [NSMutableDictionary dictionaryWithCapacity:capacity];
            for (NSNumber *pidKey in sClosed) {
                GFYNetSource *totals = sClosed[pidKey];
                agg[aggCount] = (GFYNetAgg){ .pid = totals.pid, .rx = totals.rx, .tx = totals.tx };
                indexByPid[pidKey] = @(aggCount);
                aggCount++;
            }
            for (NSValue *key in sSources) {
                GFYNetSource *entry = sSources[key];
                int pid = entry.pid;
                if (pid == 0) continue;
                NSNumber *pidKey = @(pid);
                NSNumber *idxNum = indexByPid[pidKey];
                if (idxNum) {
                    NSUInteger idx = [idxNum unsignedIntegerValue];
                    agg[idx].rx += entry.rx;
                    agg[idx].tx += entry.tx;
                } else {
                    agg[aggCount] = (GFYNetAgg){ .pid = pid, .rx = entry.rx, .tx = entry.tx };
                    indexByPid[pidKey] = @(aggCount);
                    aggCount++;
                }
            }
            for (NSUInteger i = 0; i < aggCount; i++) {
                result[@(agg[i].pid)] = @[@(agg[i].rx), @(agg[i].tx)];
            }
            free(agg);
        }
        // Ended processes never come back: drop their closed totals if unbounded;
        // the map is bounded by the number of pids seen.
        if (sClosed.count > 4096) [sClosed removeAllObjects];
    });
    return (__bridge_retained CFDictionaryRef)result;
}
