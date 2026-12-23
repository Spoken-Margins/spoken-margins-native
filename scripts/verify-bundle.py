#!/usr/bin/env python3
"""Check built share-extension wiring; does not prove Safari discovery or delivery."""
import argparse
from pathlib import Path
import plistlib
import subprocess

ROOT = Path(__file__).resolve().parents[1]
# A ceiling, never the expected time (the check takes about a second). The app phase runs this right after the
# simulator boots, when a hosted Mac's load average reads 120 to 270; a 15-second limit there ended 6 branch-t3 runs
# in 30 days as runner faults with nothing wrong in the bundle (#6547). Below verify-tests.py's 180 s step budget, so
# this script's own error is the one that names a hang.
PREPROCESSOR_CHECK_CEILING_SECONDS = 150


def inspect_bundle(app):
    with (app / 'Info.plist').open('rb') as source:
        info = plistlib.load(source)
    exported = {item['UTTypeIdentifier'] for item in info.get('UTExportedTypeDeclarations', [])}
    if 'com.spokenmargins.package' not in exported:
        raise ValueError('Built app does not export the package UTI')
    extension = app / 'PlugIns/SpokenMarginsShareExtension.appex'
    with (extension / 'Info.plist').open('rb') as source:
        metadata = plistlib.load(source)['NSExtension']
    if metadata['NSExtensionPointIdentifier'] != 'com.apple.share-services':
        raise ValueError('Wrong share extension point')
    principal = metadata['NSExtensionPrincipalClass']
    if '$(' in principal or not principal.endswith('.SourceLinkShareViewController'):
        raise ValueError('Unresolved or wrong share principal class')
    attributes = metadata['NSExtensionAttributes']
    rule = attributes['NSExtensionActivationRule']
    for identifier in ('com.spokenmargins.package', 'com.adobe.pdf', 'public.url', 'public.text',
                       'org.openxmlformats.wordprocessingml.document', 'com.apple.property-list', 'public.audio'):
        if f'UTI-CONFORMS-TO "{identifier}"' not in rule:
            raise ValueError(f'Activation metadata omits {identifier}')
    resource = extension / (attributes['NSExtensionJavaScriptPreprocessingFile'] + '.js')
    if not resource.is_file():
        raise ValueError('Declared Safari preprocessing resource is absent from built extension')
    return resource


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    args = parser.parse_args()
    resource = inspect_bundle(args.app)
    subprocess.run(['node', str(ROOT / 'scripts/check-share-preprocessor.cjs'), str(resource)], check=True,
                   timeout=PREPROCESSOR_CHECK_CEILING_SECONDS)
    print('Built app UTI and share-extension metadata: passed')
    # The Siri phrases (#4814): a build that drops them fails here, not on the owner's phone.
    import app_shortcuts_bundle
    if app_shortcuts_bundle.main([str(args.app)]):
        raise SystemExit(1)


if __name__ == '__main__':
    main()
