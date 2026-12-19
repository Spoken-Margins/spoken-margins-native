// Test-only: draws the web app's layers on their own, so layer-focus.spec.ts can open and close each one with the
// keyboard and check where focus lands (#6582). `?scene=<name>` picks what is drawn. Never built or deployed.
import { useState } from 'react';
import { createRoot } from 'react-dom/client';
import { Layer } from '../../src/app/Layer.tsx';
import { Pitch } from '../../src/app/screens/AnswerOffer.tsx';
import '../../src/app/styles.css';

/** A screen underneath, as Now Playing and the friend's arrival are: a Play button, and an app card the tap hides. */
function PitchScene() {
  const [card, setCard] = useState(true);
  const [pitch, setPitch] = useState(false);
  const [presses, setPresses] = useState(0);
  const canGetApp = new URLSearchParams(location.search).get('app') !== 'no';
  return (
    <div role="dialog" aria-modal="true" aria-label="Episode">
      <button type="button" className="play-button" aria-label="Play" onClick={() => setPresses((n) => n + 1)}>
        Play
      </button>
      <output data-testid="presses">{presses}</output>
      {card && (
        <section aria-label="App card">
          <button
            type="button"
            onClick={() => {
              setCard(false);
              setPitch(true);
            }}
          >
            See what it does
          </button>
        </section>
      )}
      {pitch && <Pitch who="Maya" canGetApp={canGetApp} onClose={() => setPitch(false)} />}
    </div>
  );
}

/** A plain layer whose opener stays on screen. */
function LayerScene() {
  const [open, setOpen] = useState(false);
  return (
    <>
      <button type="button">Before</button>
      <button type="button" onClick={() => setOpen(true)}>
        Open layer
      </button>
      {open && (
        <Layer className="harness-layer" label="Test layer" onClose={() => setOpen(false)}>
          <button type="button">First</button>
          <button type="button" onClick={() => setOpen(false)}>
            Last
          </button>
        </Layer>
      )}
    </>
  );
}

const scenes: Record<string, () => React.JSX.Element> = { pitch: PitchScene, layer: LayerScene };
const Scene = scenes[new URLSearchParams(location.search).get('scene') ?? ''] ?? LayerScene;
// No StrictMode, as in the app (src/app/main.tsx).
createRoot(document.getElementById('root')!).render(<Scene />);
