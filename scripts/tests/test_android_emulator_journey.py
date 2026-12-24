"""The emulator journey's two readers: the media session dump and the screen dump (android-emulator.yml)."""
import unittest

from scripts import android_emulator_journey as journey

DUMP = """MEDIA SESSION SERVICE (dumpsys media_session)
  Sessions Stack - have 2 sessions:
    other com.example.music/other (userId=0)
      package=com.example.music
      state=PlaybackState {state=PLAYING(3), position=99000, buffered position=0, speed=1.0}
    androidx.media3.session.id. com.spokenmargins.listener/androidx.media3.session.id./2 (userId=0)
      ownerPid=4242, ownerUid=10190, userId=0
      package=com.spokenmargins.listener
      state=%s
      audioAttrs=AudioAttributes: usage=USAGE_MEDIA
"""


class PlaybackTests(unittest.TestCase):
    def read(self, state):
        return journey.playback(DUMP % state)

    def test_named_and_numbered_states(self):
        self.assertEqual(self.read("PlaybackState {state=PLAYING(3), position=1234, buffered position=0}"), ("PLAYING", 1234))
        self.assertEqual(self.read("PlaybackState {state=3, position=50, buffered position=0}"), ("PLAYING", 50))
        self.assertEqual(self.read("PlaybackState {state=BUFFERING(6), position=0}"), ("BUFFERING", 0))
        self.assertEqual(self.read("PlaybackState {state=2, position=7}"), ("PAUSED", 7))

    def test_another_apps_session_is_not_read(self):
        # The other app is playing; ours has no state at all.
        self.assertIsNone(self.read("null"))
        self.assertIsNone(journey.playback(""))


class ScreenTests(unittest.TestCase):
    XML = ("<?xml version='1.0' encoding='UTF-8'?><hierarchy>"
           '<node text="Emulator check" content-desc="" bounds="[0,900][100,1000]"/>'
           '<node text="Emulator check" content-desc="" bounds="[0,100][100,200]">'
           '<node text="" content-desc="Play Emulator check" bounds="[10,300][30,320]"/></node>'
           '<node text="Play" content-desc="" bounds="[0,0][0,0]"/></hierarchy>')

    def test_text_or_description_in_full_topmost_first(self):
        screen = journey.nodes(self.XML)
        self.assertEqual(journey.find(screen, "Emulator check")[3], 150)
        self.assertEqual(journey.find(screen, "Play Emulator check.*")[2:], (20, 310))
        # A part of a description is not a match, and a node with no size cannot be tapped.
        self.assertIsNone(journey.find(screen, "Play"))


if __name__ == "__main__":
    unittest.main()
