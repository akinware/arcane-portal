"""Where `swift build` put the debug modules and objects the checks compile against.

Swift Build in Xcode 27 links `.build/debug` to `.build/out/Products/Debug`; other toolchains lay `.build` out
differently, so the checks look for the folder that holds `NXLibraryCore.swiftmodule` and `NXLibraryCore.o`.
"""
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


def debug_products():
    build = ROOT / '.build'
    candidates = [build / 'debug', *sorted(build.glob('*/debug')), *sorted(build.glob('*/Products/Debug')),
                  *sorted(build.glob('*/*/Products/Debug'))]
    for folder in candidates:
        if (folder / 'NXLibraryCore.o').is_file() and (folder / 'NXLibraryCore.swiftmodule').exists():
            return folder.resolve()
    found = sorted(str(path.relative_to(build)) for path in build.glob('**/NXLibraryCore.[os]*')
                   if 'checkouts' not in path.parts)[:20]
    raise SystemExit('No debug build of NXLibraryCore (run swift test --build-system swiftbuild first). '
                     f'Found: {found or "nothing"}')


BIN = debug_products()
