#!/usr/bin/env python3
import importlib.util, json, os, pathlib, shutil, stat, subprocess, sys, tempfile

root=pathlib.Path(__file__).resolve().parent
p=root/"freenet_hub_linux.py"
spec=importlib.util.spec_from_file_location("fnh_private_state",p)
m=importlib.util.module_from_spec(spec);spec.loader.exec_module(m)

with tempfile.TemporaryDirectory(prefix="fnh-private-") as td:
    base=pathlib.Path(td)/"FreeNetHub"
    old=(m.STATE,m.EVIDENCE,m.TOR_STATE,m.SESSION)
    m.STATE=base
    m.EVIDENCE=base/"evidence"
    m.TOR_STATE=base/"tor"
    m.SESSION=base/"session.json"
    try:
        m.ensure_dirs()
        m.set_session("WARP_TRIAL","system",{"guard_token":"dummy-token"})
        modes={
            "state":stat.S_IMODE(m.STATE.stat().st_mode),
            "evidence":stat.S_IMODE(m.EVIDENCE.stat().st_mode),
            "tor":stat.S_IMODE(m.TOR_STATE.stat().st_mode),
            "session":stat.S_IMODE(m.SESSION.stat().st_mode),
        }
    finally:
        m.STATE,m.EVIDENCE,m.TOR_STATE,m.SESSION=old

with tempfile.TemporaryDirectory(prefix="fnh-guard-") as td:
    d=pathlib.Path(td)
    guard=d/"warp_guard.py"
    shutil.copyfile(root/"warp_guard.py",guard)
    token="a"*32
    keep=d/("warp_keep_"+token+".ok")
    log=d/("warp_guard_"+token+".log")
    session=d/"session.json"
    keep.write_text("confirmed\n",encoding="utf-8")
    session.write_text(json.dumps({"mode":"WARP_TRIAL","detail":{"guard_token":token}}),encoding="utf-8")
    subprocess.run([sys.executable,str(guard),token,"0",str(keep),str(log)],check=True,timeout=10)
    guard_mode=stat.S_IMODE(log.stat().st_mode)
    assert not keep.exists() and log.read_text(encoding="utf-8")=="KEEP "+token+"\n"

    foreign=d/"FOREIGN_USER_NOT_OWNED"
    foreign.write_bytes(b"FOREIGN_CONTENT_UNTOUCHED")
    bad=subprocess.run([sys.executable,str(guard),token,"0",str(foreign),str(log)],
                       capture_output=True,text=True,timeout=10)
    assert bad.returncode!=0 and "WARP_GUARD_DESTINATION_NOT_CANONICAL" in bad.stderr
    assert foreign.read_bytes()==b"FOREIGN_CONTENT_UNTOUCHED"
    bad_token=subprocess.run([sys.executable,str(guard),"../outside","0",str(foreign),str(log)],
                             capture_output=True,text=True,timeout=10)
    assert bad_token.returncode!=0 and "WARP_GUARD_TRIAL_IDENTITY_INVALID" in bad_token.stderr

    symlink_token="b"*32
    symlink_keep=d/("warp_keep_"+symlink_token+".ok")
    symlink_log=d/("warp_guard_"+symlink_token+".log")
    symlink_keep.write_text("confirmed\n",encoding="utf-8")
    symlink_log.symlink_to(foreign)
    bad_link=subprocess.run([sys.executable,str(guard),symlink_token,"0",str(symlink_keep),str(symlink_log)],
                            capture_output=True,text=True,timeout=10)
    assert bad_link.returncode!=0 and foreign.read_bytes()==b"FOREIGN_CONTENT_UNTOUCHED"
    assert symlink_keep.exists()
    guard_security_ok=True

out={
    "ok":modes=={"state":0o700,"evidence":0o700,"tor":0o700,"session":0o600} and guard_mode==0o600 and guard_security_ok,
    "modes":{k:oct(v) for k,v in modes.items()},
    "guard_log":oct(guard_mode),
    "foreign_guard_paths_rejected":guard_security_ok,
}
print(json.dumps(out,indent=2))
raise SystemExit(0 if out["ok"] else 2)
