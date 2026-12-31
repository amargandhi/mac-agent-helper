/* 7a. Replay: Play again starts the three saved replays from their first frame. With Reduce Motion they are the stills and the button goes. */
import { quiet } from '../kit/mah.js';
export default section => {
  const again = section.querySelector('.replay-again'), imgs = [...section.querySelectorAll('.replay-cards img')];
  const show = () => { again.hidden = quiet.matches; }; show(); quiet.addEventListener?.('change', show);
  again.addEventListener('click', () => { for (const i of imgs) { const s = i.currentSrc || i.src; i.src = ''; i.src = s.startsWith('data:') ? s : s.replace(/[?#].*$/, '') + '?' + Date.now(); } });
};
