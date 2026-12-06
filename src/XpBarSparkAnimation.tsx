import { useEffect, useRef } from 'react';

const palette: Record<string, string | null> = {
  '.': null,
  R: '#DC2626',
  O: '#F97316',
  Y: '#FACC15',
  W: '#FEF9C3',
  S: '#FFFFFF',
};

const frames = [
  [
    '.......OO.......',
    '......OYYO......',
    '..R..OYYYYO..R..',
    '...ROYYWWYYOR...',
    '....OYYWWYYO....',
    '..ROYYWWWWYYOR..',
    'OOOYYWWSSWWYYOOO',
    'OYYYWWSSSSWWYYYO',
    'OYYYWWSSSSWWYYYO',
    'OOOYYWWSSWWYYOOO',
    '..ROYYWWWWYYOR..',
    '....OYYWWYYO....',
    '...ROYYWWYYOR...',
    '..R..OYYYYO..R..',
    '......OYYO......',
    '.......OO.......',
  ],
  [
    '................',
    '.......YY.......',
    '.....O.YY.O.....',
    '....OY.WW.YO....',
    '.....OYYYYO.....',
    '...ROYYWWYYOR...',
    '.OOYYWWSSWWYYOO.',
    '.YYWWSSSSSSWWYY.',
    '.YYWWSSSSSSWWYY.',
    '.OOYYWWSSWWYYOO.',
    '...ROYYWWYYOR...',
    '.....OYYYYO.....',
    '....OY.WW.YO....',
    '.....O.YY.O.....',
    '.......YY.......',
    '................',
  ],
  [
    '......O..O......',
    '.......YY.......',
    '...R..OYYO..R...',
    '.....OYYYYO.....',
    '....OYYWWYYO....',
    '..ROYYWWWWYYOR..',
    'OOOYYWWSSWWYYOOO',
    'OYYYWWSSSSWWYYYO',
    'OYYYWWSSSSWWYYYO',
    'OOOYYWWSSWWYYOOO',
    '..ROYYWWWWYYOR..',
    '....OYYWWYYO....',
    '.....OYYYYO.....',
    '...R..OYYO..R...',
    '.......YY.......',
    '......O..O......',
  ],
];

export function XpBarSparkAnimation() {
  const canvasRef = useRef<HTMLCanvasElement>(null);

  useEffect(() => {
    const canvas = canvasRef.current;
    const context = canvas?.getContext('2d');
    if (!canvas || !context) return;

    let frame = 0;
    const draw = () => {
      context.clearRect(0, 0, canvas.width, canvas.height);
      context.imageSmoothingEnabled = false;
      frames[frame].forEach((row, y) => {
        for (let x = 0; x < canvas.width; x += 1) {
          const color = palette[row[x]];
          if (color) {
            context.fillStyle = color;
            context.fillRect(x, y, 1, 1);
          }
        }
      });
      frame = (frame + 1) % frames.length;
    };

    draw();
    const interval = window.setInterval(draw, 140);
    return () => window.clearInterval(interval);
  }, []);

  return <canvas className="xp-bar-spark" ref={canvasRef} width={16} height={16} aria-hidden="true" />;
}
