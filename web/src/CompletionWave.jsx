import React, { useEffect, useRef } from 'react';

export default function CompletionWave({ paused }) {
  const canvas = useRef(null);
  const animation = useRef({ elapsed: 0, beat: -1, jumps: [] });

  useEffect(() => {
    const surface = canvas.current;
    const ctx = surface.getContext('2d');
    if (!ctx) return;
    const motion = window.matchMedia('(prefers-reduced-motion: reduce)');
    let frame;
    let previousTime = null;
    const state = animation.current;

    function draw(time) {
      const width = surface.clientWidth;
      const height = surface.clientHeight;
      const scale = window.devicePixelRatio || 1;
      const w = Math.round(width * scale);
      const h = Math.round(height * scale);
      if (surface.width !== w || surface.height !== h) {
        surface.width = w;
        surface.height = h;
      }
      ctx.setTransform(scale, 0, 0, scale, 0, 0);
      ctx.clearRect(0, 0, width, height);
      const moving = !paused && !motion.matches;
      if (moving && previousTime !== null) state.elapsed += Math.max(0, time - previousTime);
      previousTime = moving ? time : null;
      const beats = state.elapsed * 138 / 60000;
      const beat = Math.floor(beats);
      if (beat !== state.beat) {
        state.beat = beat;
        state.jumps = Array.from({ length: 3 }, (_, i) => ({
          center: (i + Math.random()) / 3,
          lift: (i === beat % 3 ? -1 : 1) * (6 + Math.random() * 5)
        }));
      }
      const pulse = Math.sin(Math.PI * (beats % 1)) ** 2;
      function y(x, depth) {
        const t = x / Math.max(width, 1);
        let displacement = 0;
        for (const jump of state.jumps) {
          displacement += jump.lift * Math.exp(-((t - jump.center) ** 2) / .005);
        }
        const envelope = Math.sin(Math.PI * t);
        const standingWave = Math.sin(t * Math.PI * 6 + depth * 1.35) *
          (motion.matches ? 1 : Math.cos(beats * Math.PI));
        return height / 2 + envelope * ((depth - .5) * 7 + pulse * displacement + 12 * standingWave);
      }
      const glass = ctx.createLinearGradient(0, 4, 0, height);
      glass.addColorStop(0, '#e8ddff');
      glass.addColorStop(.35, '#ae87ff');
      glass.addColorStop(.58, '#874efe');
      glass.addColorStop(.8, '#6238ba');
      glass.addColorStop(1, '#c6aaff');
      ctx.beginPath();
      ctx.moveTo(0, y(0, 0));
      for (let x = 0; x < width; x += 2) ctx.lineTo(x, y(x, 0));
      ctx.lineTo(width, y(width, 0));
      for (let x = width; x > 0; x -= 2) ctx.lineTo(x, y(x, 1));
      ctx.lineTo(0, y(0, 1));
      ctx.closePath();
      ctx.fillStyle = glass;
      ctx.globalAlpha = .88;
      ctx.fill();
      ctx.globalAlpha = 1;
      for (let row = 0; row <= 6; row++) {
        const depth = row / 6;
        ctx.beginPath();
        ctx.moveTo(0, y(0, depth));
        for (let x = 2; x < width; x += 2) ctx.lineTo(x, y(x, depth));
        ctx.lineTo(width, y(width, depth));
        ctx.strokeStyle = row === 0 ? '#e8ddff' : row === 6 ? '#6538bf' : '#d7c4ff99';
        ctx.lineWidth = row % 6 === 0 ? 1.2 : .55;
        ctx.stroke();
      }
      ctx.beginPath();
      for (let x = 0; x <= width; x += 6) {
        ctx.moveTo(x, y(x, 0));
        for (let row = 1; row <= 6; row++) ctx.lineTo(x, y(x, row / 6));
      }
      ctx.strokeStyle = '#eadfffa6';
      ctx.lineWidth = .55;
      ctx.stroke();
      if (moving && width) frame = requestAnimationFrame(draw);
    }
    function refresh() {
      cancelAnimationFrame(frame);
      draw(performance.now());
    }
    const resize = new ResizeObserver(refresh);
    resize.observe(surface);
    motion.addEventListener('change', refresh);
    refresh();
    return () => {
      cancelAnimationFrame(frame);
      resize.disconnect();
      motion.removeEventListener('change', refresh);
    };
  }, [paused]);

  return <canvas ref={canvas} className="completion-wave" aria-hidden="true" />;
}
