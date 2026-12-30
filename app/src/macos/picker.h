#pragma once
#import <Foundation/Foundation.h>
#include "mac.h"
#include "target.h"
@class SCContentFilter; // its header can't be mixed with FFmpeg's

namespace Mac {
// Without Screen Recording access: the user chooses each display in macOS's own dialog, and that choice is the permission.
// A new choice cancels the previous ones that aren't being captured yet, so each display starts before asking for the next.
class Picker
{
public:
    struct Request { quint32 id; bool isVirtual; };
    struct Answers { // any of them may delete the picker
        std::function<void(int n, SCContentFilter *)> chosen; // the user chose display n: capture it, then call next()
        std::function<void()> done;                           // there are none left to ask for
        std::function<void(const QString &reason)> refused;
    };
    virtual ~Picker() = default;
    virtual void pick(const QList<Request> &displays, Answers answers) = 0;
    virtual void next() = 0;
};
std::unique_ptr<Picker> picker();
// The display chosen in the dialog. Before macOS 15.2 there is no id (0), only its size and maybe its place;
// between equal ones, the pointer tells, since the user has just clicked there. 0 if it can't be told.
quint32 pickedDisplay(quint32 id, const QRectF &content, const QPointF &pointer, const QList<Output> &outputs);

// What macOS allows. Tests replace it.
struct Access {
    std::function<bool()> record = &canRecord, control = &canControl;
    std::function<std::unique_ptr<Picker>()> picker = &Mac::picker; // without it, both permissions are needed
    int patience = 120000; // ms to answer each question
};
std::unique_ptr<Target> target(Access access, std::function<void(CGEventRef)> collect = {}, std::function<QPointF()> cursor = {});
}
