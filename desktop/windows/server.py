"""Windows PyInstaller entry point. The native WebView2 host starts this process."""
from backend.__main__ import main

if __name__ == "__main__":
    raise SystemExit(main())
