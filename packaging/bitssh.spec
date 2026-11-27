# -*- mode: python ; coding: utf-8 -*-
from pathlib import Path
from PyInstaller.utils.hooks import collect_all, collect_submodules

ROOT = Path(SPECPATH).resolve().parent
frontend = ROOT / 'frontend' / 'dist'
if not (frontend / 'index.html').is_file():
    raise SystemExit('Build frontend/dist before packaging the Windows backend')

datas = [(str(frontend), 'frontend_dist')]
binaries = []
hidden = []
for pkg in ('asyncssh', 'uvicorn', 'backend'):
    data, bins, imports = collect_all(pkg)
    datas.extend(data)
    binaries.extend(bins)
    hidden.extend(imports)
hidden += collect_submodules('uvicorn.protocols')

a = Analysis([str(ROOT / 'desktop' / 'windows' / 'server.py')], pathex=[str(ROOT)],
             binaries=binaries, datas=datas, hiddenimports=hidden,
             excludes=['PyQt6', 'PyQt5', 'PySide6', 'PySide2', 'tkinter', 'matplotlib', 'numpy'])
pyz = PYZ(a.pure)
exe = EXE(pyz, a.scripts, [], exclude_binaries=True, name='bitssh-server',
          console=False, upx=False)
coll = COLLECT(exe, a.binaries, a.datas, strip=False, upx=False, name='server')
