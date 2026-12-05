import sys, time, collections
import subprocess; sys.path.insert(0, subprocess.check_output(["xcrun","lldb","-P"]).decode().strip())
import lldb
pid = int(sys.argv[1]); regex = sys.argv[2]; module = sys.argv[3] if len(sys.argv) > 3 and sys.argv[3] != "-" else None
secs = float(sys.argv[4]) if len(sys.argv) > 4 else 10
dbg = lldb.SBDebugger.Create(); dbg.SetAsync(True)
target = dbg.CreateTarget("")
err = lldb.SBError()
proc = target.AttachToProcessWithID(dbg.GetListener(), pid, err)
if not err.Success(): print("attach failed", err); sys.exit(1)
time.sleep(1)
bp = target.BreakpointCreateByRegex(regex, module) if module else target.BreakpointCreateByRegex(regex)
print("locations", bp.GetNumLocations(), flush=True)
proc.Continue()
counts = collections.Counter(); samples = {}
listener = dbg.GetListener(); ev = lldb.SBEvent()
end = time.time() + secs; hits = 0
while time.time() < end:
    if listener.WaitForEvent(1, ev):
        if lldb.SBProcess.GetStateFromEvent(ev) == lldb.eStateStopped:
            for t in proc:
                if t.GetStopReason() == lldb.eStopReasonBreakpoint:
                    fr = [ (t.GetFrameAtIndex(i).GetFunctionName() or "?")[:150] for i in range(min(30, t.GetNumFrames())) ]
                    key = " <- ".join(fr[:4])
                    counts[key] += 1; hits += 1
                    if key not in samples: samples[key] = fr
            proc.Continue()
bp.SetEnabled(False); target.BreakpointDelete(bp.GetID())
proc.Stop(); time.sleep(0.5); proc.Detach()
print("hits", hits)
for k, c in counts.most_common(15):
    print("\n==", c, "x");  print("\n   ".join(samples[k]))
