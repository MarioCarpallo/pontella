#import <AppKit/AppKit.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>
#include "picker.h"
#include <QTimer>

@interface PontellaPickerObserver : NSObject <SCContentSharingPickerObserver>
@property(copy) void (^answer)(SCContentFilter *, NSError *); // neither: cancelled
@end
@implementation PontellaPickerObserver
- (void)contentSharingPicker:(SCContentSharingPicker *)p didCancelForStream:(SCStream *)s { self.answer(nil, nil); }
- (void)contentSharingPicker:(SCContentSharingPicker *)p didUpdateWithFilter:(SCContentFilter *)f forStream:(SCStream *)s { self.answer(f, nil); }
- (void)contentSharingPickerStartDidFailWithError:(NSError *)error { self.answer(nil, error); }
@end

quint32 Mac::pickedDisplay(quint32 id, const QRectF &content, const QPointF &pointer, const QList<Output> &outputs)
{
    const bool placed = !content.topLeft().isNull(); // macOS may leave out the place: always 0,0
    QList<Output> alike;
    for (const auto &o : outputs) {
        if (id && o.id == id) return id;
        if (id || qAbs(o.points.width() - content.width()) > 1 || qAbs(o.points.height() - content.height()) > 1) continue;
        if (!placed || (o.points.topLeft() - content.topLeft()).manhattanLength() <= 1) alike << o;
    }
    if (alike.size() == 1) return alike.first().id;
    for (const auto &o : std::as_const(alike)) if (QRectF(o.points).contains(pointer)) return o.id;
    return 0;
}

namespace {
QList<Mac::Output> activeDisplays()
{
    CGDirectDisplayID ids[32];
    uint32_t n = 0;
    QList<Mac::Output> l;
    if (CGGetActiveDisplayList(32, ids, &n) != kCGErrorSuccess) return l;
    for (uint32_t i = 0; i < n; ++i) l << Mac::Output{ids[i], QRectF::fromCGRect(CGDisplayBounds(ids[i])).toRect(), {}};
    return l;
}

NSScreen *screenFor(CGDirectDisplayID id)
{
    for (NSScreen *s in NSScreen.screens) if ([s.deviceDescription[@"NSScreenNumber"] unsignedIntValue] == id) return s;
    return nil;
}

CGPoint pointerPosition()
{
    auto ev = CGEventCreate(nullptr);
    if (!ev) return CGPointZero;
    const auto p = CGEventGetLocation(ev);
    CFRelease(ev);
    return p;
}

class SystemPicker final : public Mac::Picker
{
public:
    SystemPicker()
    {
        m_hintTimer.setSingleShot(true);
        m_nextTimer.setSingleShot(true);
        QObject::connect(&m_hintTimer, &QTimer::timeout, &m_hintTimer, [this] { showHint(); });
        QObject::connect(&m_nextTimer, &QTimer::timeout, &m_nextTimer, [this] { ask(); });
    }
    ~SystemPicker() override
    {
        hideHint();
        if (!m_observer) return;
        [SCContentSharingPicker.sharedPicker removeObserver:m_observer];
        SCContentSharingPicker.sharedPicker.active = NO;
    }
    void pick(const QList<Request> &displays, Answers answers) override
    {
        m_requests = displays;
        m_answers = std::move(answers);
        std::weak_ptr lifetime(m_lifetime);
        m_observer = [PontellaPickerObserver new];
        m_observer.answer = ^(SCContentFilter *filter, NSError *error) {
            dispatch_async(dispatch_get_main_queue(), ^{ if (!lifetime.expired()) answered(filter, error); });
        };
        auto *p = SCContentSharingPicker.sharedPicker;
        [p addObserver:m_observer];
        SCContentSharingPickerConfiguration *c = [SCContentSharingPickerConfiguration new];
        c.allowedPickerModes = SCContentSharingPickerModeSingleDisplay;
        c.allowsChangingSelectedContent = NO;
        p.defaultConfiguration = c;
        p.maximumStreamCount = @(Monitor::Max); // with fewer, macOS doesn't ask while another display is being captured
        p.active = YES; // until the session ends: the streams come from it
        ask();
    }
    void next() override
    {
        if (pending()) { m_nextTimer.start(400); return; } // let the dialog close first
        const auto done = m_answers.done;
        done();
    }

private:
    const Request *pending() const
    {
        for (const auto &r : m_requests) if (!m_chosen.contains(r.id)) return &r;
        return nullptr;
    }
    void ask()
    {
        m_asking = true;
        [SCContentSharingPicker.sharedPicker presentPickerUsingContentStyle:SCShareableContentStyleDisplay];
        // With a single display there is nothing to explain.
        if (activeDisplays().size() > 1) m_hintTimer.start(700);
    }
    void refuse(const QString &reason)
    {
        const auto refused = m_answers.refused;
        refused(reason);
    }
    void answered(SCContentFilter *filter, NSError *error)
    {
        if (!std::exchange(m_asking, false)) return;
        const auto pointer = QPointF::fromCGPoint(pointerPosition()); // hiding the hint may move it
        hideHint();
        if (error) {
            qWarning("screen picker: %s", error.localizedDescription.UTF8String);
            refuse(Target::tr("macOS couldn’t ask which screen to share. An administrator can allow Screen Recording in Mac permissions."));
            return;
        }
        if (!filter) {
            refuse(Target::tr("No screen was chosen in the macOS dialog, so there is nothing to show on the other computer."));
            return;
        }
        quint32 id = 0;
        if (@available(macOS 15.2, *)) id = filter.includedDisplays.firstObject.displayID;
        id = Mac::pickedDisplay(id, QRectF::fromCGRect(filter.contentRect), pointer, activeDisplays());
        int n = m_requests.size() - 1;
        while (n >= 0 && m_requests[n].id != id) --n;
        if (n < 0 || m_chosen.contains(id)) {
            if (++m_wrong < 3) m_nextTimer.start(400);
            else refuse(Target::tr("The screen chosen in the macOS dialog wasn’t the one to show on the other computer. Connect again to try once more."));
            return;
        }
        m_wrong = 0;
        m_chosen << id;
        const auto chosen = m_answers.chosen;
        chosen(n, filter);
    }

    // The dialog appears on every display, and one that is only visible on the other computer can't be seen from here.
    void showHint()
    {
        const auto *r = pending();
        NSScreen *target = r ? screenFor(r->id) : nil;
        NSScreen *visible = r && r->isVirtual ? NSScreen.screens.firstObject : target;
        if (!m_asking || !visible) return;
        const QString text = r->isVirtual
            ? Target::tr("macOS is asking which screen to share. Choose “%1”: you can’t see it from here, but the pointer is already on it, so one click is enough.").arg(QString::fromNSString(target.localizedName))
            : Target::tr("macOS is asking which screen to share. Choose this one.");
        NSTextField *label = [NSTextField wrappingLabelWithString:text.toNSString()];
        label.font = [NSFont systemFontOfSize:15 weight:NSFontWeightMedium];
        label.alignment = NSTextAlignmentCenter;
        label.selectable = NO;
        label.preferredMaxLayoutWidth = 420;
        const NSSize s = label.fittingSize;
        label.frame = NSMakeRect(24, 18, s.width, s.height);
        NSVisualEffectView *view = [[NSVisualEffectView alloc] initWithFrame:NSMakeRect(0, 0, s.width + 48, s.height + 36)];
        view.material = NSVisualEffectMaterialHUDWindow;
        view.state = NSVisualEffectStateActive;
        view.wantsLayer = YES;
        view.layer.cornerRadius = 16;
        view.layer.masksToBounds = YES;
        [view addSubview:label];
        m_hint = [[NSPanel alloc] initWithContentRect:view.frame styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                                              backing:NSBackingStoreBuffered defer:NO];
        m_hint.releasedWhenClosed = NO;
        m_hint.level = CGShieldingWindowLevel();
        m_hint.ignoresMouseEvents = YES;
        m_hint.opaque = NO;
        m_hint.backgroundColor = NSColor.clearColor;
        m_hint.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenAuxiliary;
        m_hint.contentView = view;
        const NSRect f = visible.visibleFrame;
        [m_hint setFrameOrigin:NSMakePoint(NSMidX(f) - NSWidth(view.frame) / 2, NSMaxY(f) - NSHeight(view.frame) - 60)];
        [m_hint orderFrontRegardless];
        if (!r->isVirtual) return;
        m_pointer = pointerPosition();
        m_moved = r->id;
        const auto b = CGDisplayBounds(r->id);
        movePointer(CGPointMake(CGRectGetMidX(b), CGRectGetMidY(b)));
    }
    void hideHint()
    {
        m_hintTimer.stop();
        [m_hint orderOut:nil];
        m_hint = nil;
        // Give the pointer back unless the user has already moved it to another display.
        if (const auto id = std::exchange(m_moved, 0); id && CGRectContainsPoint(CGDisplayBounds(id), pointerPosition())) movePointer(m_pointer);
    }
    static void movePointer(CGPoint p)
    {
        CGWarpMouseCursorPosition(p);
        CGAssociateMouseAndMouseCursorPosition(true); // otherwise the mouse stays still for a moment
    }

    QList<Request> m_requests;
    QList<quint32> m_chosen;
    Answers m_answers;
    PontellaPickerObserver *m_observer = nil;
    NSPanel *m_hint = nil;
    QTimer m_hintTimer, m_nextTimer;
    CGPoint m_pointer{};
    quint32 m_moved = 0;
    int m_wrong = 0;
    bool m_asking = false;
    std::shared_ptr<int> m_lifetime = std::make_shared<int>(0);
};
}

std::unique_ptr<Mac::Picker> Mac::picker() { return std::make_unique<SystemPicker>(); }
