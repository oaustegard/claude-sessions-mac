// The built-in sounds, made with WebAudio so they need no files. Each
// function schedules its notes on `ctx` into `dest` starting at time t0 and
// returns how long the sound lasts in seconds. A single voice peaks near 0.3.
// They sit low and soft: no note above about 400 Hz, slow attacks, rounded
// waveforms (sine, triangle) and no square or sawtooth edges, so they stay
// calm for pets and people nearby.
(function (root) {
  'use strict';

  const noiseBuffers = new WeakMap();
  const longNoiseBuffers = new WeakMap();

  function noise(ctx) {
    if (!noiseBuffers.has(ctx)) {
      const buf = ctx.createBuffer(1, Math.ceil(ctx.sampleRate * 0.05), ctx.sampleRate);
      const data = buf.getChannelData(0);
      for (let i = 0; i < data.length; i++) data[i] = Math.random() * 2 - 1;
      noiseBuffers.set(ctx, buf);
    }
    return noiseBuffers.get(ctx);
  }

  /** A longer noise buffer for swells, so a long play does not loop audibly. */
  function longNoise(ctx) {
    if (!longNoiseBuffers.has(ctx)) {
      const buf = ctx.createBuffer(1, Math.ceil(ctx.sampleRate * 0.9), ctx.sampleRate);
      const data = buf.getChannelData(0);
      for (let i = 0; i < data.length; i++) data[i] = Math.random() * 2 - 1;
      longNoiseBuffers.set(ctx, buf);
    }
    return longNoiseBuffers.get(ctx);
  }

  /** A gain node shaped as attack-then-exponential-decay, connected to dest. */
  function envelope(ctx, dest, t0, { attack = 0.004, hold = 0, decay, peak }) {
    const g = ctx.createGain();
    g.gain.setValueAtTime(0, t0);
    g.gain.linearRampToValueAtTime(peak, t0 + attack);
    if (hold) g.gain.setValueAtTime(peak, t0 + attack + hold);
    g.gain.exponentialRampToValueAtTime(0.0001, t0 + attack + hold + decay);
    g.connect(dest);
    return g;
  }

  /** One oscillator note. freqEnd glides the pitch over `glide` seconds. */
  function tone(ctx, dest, t0, { type = 'sine', freq, freqEnd, glide = 0.1, attack, hold, decay, peak, filter }) {
    const osc = ctx.createOscillator();
    osc.type = type;
    osc.frequency.setValueAtTime(freq, t0);
    if (freqEnd) osc.frequency.exponentialRampToValueAtTime(freqEnd, t0 + glide);
    const env = envelope(ctx, dest, t0, { attack, hold, decay, peak });
    if (filter) {
      filter.connect(env);
      osc.connect(filter);
    } else {
      osc.connect(env);
    }
    const end = t0 + (attack || 0.004) + (hold || 0) + decay;
    osc.start(t0);
    osc.stop(end + 0.05);
    return end - t0;
  }

  function lowpass(ctx, t0, from, to, over) {
    const f = ctx.createBiquadFilter();
    f.type = 'lowpass';
    f.frequency.setValueAtTime(from, t0);
    if (to) f.frequency.exponentialRampToValueAtTime(to, t0 + over);
    return f;
  }

  const Synth = {
    // A soft pad: a low G3 and D4 that swell in and fade slowly.
    cloud(ctx, dest, t0) {
      tone(ctx, dest, t0, { freq: 196, attack: 0.15, hold: 0.1, decay: 0.9, peak: 0.18 });
      tone(ctx, dest, t0, { freq: 294, attack: 0.15, hold: 0.1, decay: 0.9, peak: 0.12 });
      return 1.15;
    },

    // Three soft triangle strings, G3 B3 D4, through a lowpass so they stay round.
    harp(ctx, dest, t0) {
      for (const [f, dt] of [[196, 0], [247, 0.1], [294, 0.2]]) {
        tone(ctx, dest, t0 + dt, { type: 'triangle', freq: f, decay: 0.7, peak: 0.25, filter: lowpass(ctx, t0 + dt, 1400) });
      }
      return 0.94;
    },

    // A two-note owl hoot: each note bends down a little and fades.
    hoot(ctx, dest, t0) {
      for (const [f, fEnd, dt] of [[392, 330, 0], [349, 294, 0.4]]) {
        tone(ctx, dest, t0 + dt, { freq: f, freqEnd: fEnd, glide: 0.2, attack: 0.05, hold: 0.1, decay: 0.2, peak: 0.25 });
      }
      return 0.75;
    },

    // A cello-like bowed tone: a triangle at D3 with its octave, lowpassed.
    cello(ctx, dest, t0) {
      tone(ctx, dest, t0, { type: 'triangle', freq: 147, attack: 0.08, hold: 0.15, decay: 0.4, peak: 0.28, filter: lowpass(ctx, t0, 500) });
      tone(ctx, dest, t0, { type: 'triangle', freq: 220, attack: 0.08, hold: 0.15, decay: 0.35, peak: 0.1, filter: lowpass(ctx, t0, 500) });
      return 0.63;
    },

    // A low thrum, 110 Hz with a quiet fifth above it, like a soft drum.
    thrum(ctx, dest, t0) {
      tone(ctx, dest, t0, { freq: 110, attack: 0.04, hold: 0.1, decay: 0.45, peak: 0.3 });
      tone(ctx, dest, t0, { freq: 165, attack: 0.04, hold: 0.1, decay: 0.4, peak: 0.1 });
      return 0.59;
    },

    // A breath of wind: band-limited noise that swells and fades.
    breeze(ctx, dest, t0) {
      const src = ctx.createBufferSource();
      src.buffer = longNoise(ctx);
      const bp = ctx.createBiquadFilter();
      bp.type = 'bandpass';
      bp.frequency.value = 600;
      bp.Q.value = 0.6;
      src.connect(bp);
      bp.connect(envelope(ctx, dest, t0, { attack: 0.25, hold: 0.05, decay: 0.4, peak: 0.2 }));
      src.start(t0);
      src.stop(t0 + 0.75);
      return 0.7;
    },

    // A lullaby: a falling triangle pair, C4 then G3, softened by a lowpass.
    lullaby(ctx, dest, t0) {
      for (const [f, dt] of [[262, 0], [196, 0.22]]) {
        tone(ctx, dest, t0 + dt, { type: 'triangle', freq: f, attack: 0.08, decay: 0.5, peak: 0.25, filter: lowpass(ctx, t0 + dt, 900) });
      }
      return 0.72;
    },
  };

  root.Synth = Synth;
  if (typeof module !== 'undefined' && module.exports) module.exports = Synth;
})(typeof window !== 'undefined' ? window : globalThis);
