"""Source regressions available on Windows; these do not execute Swift/iOS."""
import plistlib
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


class PrivacySourceTests(unittest.TestCase):
    def test_no_global_ats_override(self):
        for name in ['Telegram/Telegram-iOS/Info.plist', 'Telegram/Telegram-iOS/InfoBazel.plist',
                     'Telegram/WatchApp/tgwatch Watch App/Info.plist']:
            with (ROOT / name).open('rb') as stream:
                self.assertFalse(plistlib.load(stream).get('NSAppTransportSecurity', {}).get('NSAllowsArbitraryLoads', False))
        self.assertNotIn('NSAllowsArbitraryLoads', (ROOT / 'Telegram/BUILD').read_text())

    def test_host_apis_check_live_consent(self):
        source = (ROOT / 'submodules/Display/Source/FullGramPluginManager.swift').read_text(encoding='utf-8')
        for name in ['clipboardSetFn', 'clipboardGetFn', 'sendMessageFn', 'setDraftFn',
                     'httpGetFn', 'httpPostFn', 'httpRequestFn']:
            body = source.split('let ' + name + ':', 1)[1].split('\n        let ', 1)[0]
            self.assertIn('allowsSensitiveActions()', body, name)
        self.assertIn('return self.sensitiveActionsConsent && self.isSystemEnabled', source)
        self.assertNotRegex(source, r'let allow\w+ = .*sensitiveActionsConsent')
        self.assertNotIn('scheme == "https" || scheme == "http"', source)

    def test_consent_is_explicit_and_revocable(self):
        source = (ROOT / 'submodules/TelegramUI/Components/PeerInfo/PeerInfoScreen/Sources/FullGramPluginsScreen.swift').read_text(encoding='utf-8')
        self.assertIn('.sensitiveSwitch(manager.sensitiveActionsConsent)', source)
        self.assertIn('title: "Отказать"', source)
        self.assertIn('title: "Разрешить"', source)
        self.assertGreaterEqual(source.count('sensitiveActionsConsent = false'), 2)


if __name__ == '__main__':
    unittest.main()
