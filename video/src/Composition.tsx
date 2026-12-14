import React from "react";
import { AbsoluteFill, Audio, Easing, Img, Sequence, interpolate, spring, staticFile, useCurrentFrame, useVideoConfig } from "remotion";

export const FPS = 30;
const F = "-apple-system, BlinkMacSystemFont, 'SF Pro Display', 'Helvetica Neue', system-ui, sans-serif";
const MONO = "'SF Mono', ui-monospace, Menlo, monospace";
const ease = Easing.bezier(0.16, 1, 0.3, 1);
const clamp = (x: number, a = 0, b = 1) => Math.max(a, Math.min(b, x));
const rnd = (n: number) => { const x = Math.sin(n * 127.1 + 311.7) * 43758.5453; return x - Math.floor(x); };
const BEATS = [0.12, 0.4, 0.68]; // fracciones de la escena donde caen los "pops" (el audio usa las mismas)

export type Line = { id: string; start: number; dur: number; text: string };
export type Timing = { total: number; lines: Line[] };

const VCtx = React.createContext(false);
const useV = () => React.useContext(VCtx);

/* ---------- utilidades de movimiento ---------- */
const usePop = (delay: number, cfg = { damping: 11, stiffness: 140, mass: 0.7 }) => {
  const f = useCurrentFrame();
  const { fps } = useVideoConfig();
  return spring({ frame: f - delay, fps, config: cfg });
};
const useIn = (delay: number, len = 14) => ease(clamp((useCurrentFrame() - delay) / len));

/* ---------- fondo ---------- */
const Backdrop: React.FC<{ hue: number; hue2?: number }> = ({ hue, hue2 = hue + 70 }) => {
  const f = useCurrentFrame();
  const t = f / FPS;
  return (
    <AbsoluteFill style={{ background: "#060816", overflow: "hidden" }}>
      <AbsoluteFill style={{ background: `radial-gradient(1100px 800px at ${25 + Math.sin(t * 0.9) * 14}% ${20 + Math.cos(t * 0.7) * 12}%, hsla(${hue},85%,55%,.75) 0, transparent 62%), radial-gradient(1000px 760px at ${80 + Math.cos(t * 0.8) * 10}% ${70 + Math.sin(t * 0.6) * 14}%, hsla(${hue2},85%,50%,.65) 0, transparent 60%)` }} />
      <AbsoluteFill style={{ backgroundImage: "linear-gradient(rgba(255,255,255,.05) 1px, transparent 1px), linear-gradient(90deg, rgba(255,255,255,.05) 1px, transparent 1px)", backgroundSize: "90px 90px", backgroundPosition: `${(f * 1.2) % 90}px ${(f * 0.8) % 90}px`, maskImage: "radial-gradient(circle at 50% 50%, #000 20%, transparent 78%)" }} />
      {Array.from({ length: 34 }).map((_, i) => {
        const x = rnd(i) * 100, sp = 0.25 + rnd(i + 9) * 0.9, sz = 3 + rnd(i + 3) * 9;
        const y = ((rnd(i + 5) * 120 - f * sp * 0.35) % 120 + 120) % 120 - 10;
        return <div key={i} style={{ position: "absolute", left: `${x}%`, top: `${y}%`, width: sz, height: sz, borderRadius: 99, background: "rgba(255,255,255,.55)", filter: `blur(${sz > 8 ? 2 : 0}px)`, opacity: 0.25 + rnd(i + 1) * 0.5 }} />;
      })}
      <AbsoluteFill style={{ boxShadow: "inset 0 0 260px rgba(0,0,0,.65)" }} />
    </AbsoluteFill>
  );
};

/* ---------- transición de entrada ---------- */
type Kind = "circle" | "slideL" | "slideR" | "zoom" | "wipeUp" | "flash" | "glitch" | "none";
const T = 9;
const Scene: React.FC<{ from: number; dur: number; kind: Kind; hue: number; children: React.ReactNode }> = ({ from, dur, kind, hue, children }) => (
  <Sequence from={from} durationInFrames={dur} layout="none">
    <Trans kind={kind} hue={hue}>{children}</Trans>
  </Sequence>
);
const Trans: React.FC<{ kind: Kind; hue: number; children: React.ReactNode }> = ({ kind, hue, children }) => {
  const f = useCurrentFrame();
  const p = kind === "none" ? 1 : ease(clamp(f / T));
  const push = 1 + f * 0.0011;
  let st: React.CSSProperties = {};
  if (kind === "circle") st = { clipPath: `circle(${p * 142}% at 50% 50%)` };
  if (kind === "slideL") st = { transform: `translateX(${(1 - p) * 100}%)`, filter: `blur(${(1 - p) * 22}px)` };
  if (kind === "slideR") st = { transform: `translateX(${-(1 - p) * 100}%)`, filter: `blur(${(1 - p) * 22}px)` };
  if (kind === "zoom") st = { transform: `scale(${1 + (1 - p) * 1.4})`, opacity: clamp(p * 2.2), filter: `blur(${(1 - p) * 16}px)` };
  if (kind === "wipeUp") st = { clipPath: `inset(${(1 - p) * 100}% 0 0 0)` };
  if (kind === "flash") st = { opacity: clamp(p * 3), transform: `scale(${1.15 - 0.15 * p})` };
  if (kind === "glitch") {
    const j = f < T ? Math.sin(f * 9.7) * (T - f) * 7 : 0;
    st = { transform: `translateX(${j}px) skewX(${f < T ? Math.sin(f * 5) * 4 : 0}deg)`, filter: f < T ? `hue-rotate(${(T - f) * 25}deg) saturate(1.6)` : undefined, clipPath: f < 3 ? `inset(${rnd(f) * 40}% 0 ${rnd(f + 4) * 40}% 0)` : undefined };
  }
  return (
    <AbsoluteFill style={st}>
      <Backdrop hue={hue} />
      <AbsoluteFill style={{ transform: `scale(${push})` }}>{children}</AbsoluteFill>
      {kind === "flash" && <AbsoluteFill style={{ background: "#fff", opacity: (1 - p) * 0.85 }} />}
    </AbsoluteFill>
  );
};

/* ---------- piezas ---------- */
const Glass: React.FC<{ children?: React.ReactNode; style?: React.CSSProperties }> = ({ children, style }) => (
  <div style={{ borderRadius: 34, border: "1.5px solid rgba(255,255,255,.3)", background: "rgba(255,255,255,.08)", boxShadow: "0 40px 110px rgba(10,5,90,.6), inset 0 1px 0 rgba(255,255,255,.4)", overflow: "hidden", ...style }}>{children}</div>
);

const Shot: React.FC<{ src: string; delay?: number; from?: "l" | "r" | "u" | "d" | "z"; style?: React.CSSProperties; tilt?: number }> = ({ src, delay = 0, from = "z", style, tilt = 0 }) => {
  const f = useCurrentFrame();
  const p = usePop(delay, { damping: 13, stiffness: 120, mass: 0.8 });
  const o = clamp(p * 1.5);
  const d = (1 - p) * 520;
  const tx = from === "l" ? -d : from === "r" ? d : 0;
  const ty = from === "u" ? -d : from === "d" ? d : 0;
  const sc = from === "z" ? 0.5 + 0.5 * p : 1;
  const float = Math.sin((f + delay * 3) / 22) * 9;
  return (
    <div style={{ transform: `translate(${tx}px, ${ty + float}px) scale(${sc}) rotateY(${tilt * (1 - p) * 40}deg)`, opacity: o, filter: `blur(${(1 - clamp(p)) * 10}px)`, ...style }}>
      <Glass style={{ width: "100%", height: "100%" }}>
        <Img src={staticFile(src)} style={{ display: "block", width: "100%", height: "100%", objectFit: "cover" }} />
      </Glass>
    </div>
  );
};

const W: React.FC<{ t: string; d: number; size: number; color?: string; grad?: boolean; weight?: number }> = ({ t, d, size, color = "#fff", grad, weight = 900 }) => {
  const p = usePop(d, { damping: 9, stiffness: 170, mass: 0.6 });
  return (
    <span style={{ display: "inline-block", transform: `translateY(${(1 - p) * 60}px) scale(${0.5 + 0.5 * p}) rotate(${(1 - p) * -7}deg)`, opacity: clamp(p * 2), fontSize: size, fontWeight: weight, letterSpacing: -size * 0.03, lineHeight: 1.02, color, marginRight: size * 0.22, padding: "0 0.08em", ...(grad ? { background: "linear-gradient(90deg,#9fe8ff,#b9a6ff,#ff9ad5)", WebkitBackgroundClip: "text", color: "transparent" } : {}) }}>{t}</span>
  );
};

const Chip: React.FC<{ children: React.ReactNode; d: number; c?: string; size?: number }> = ({ children, d, c = "#9fe8ff", size = 34 }) => {
  const p = usePop(d);
  return <div style={{ display: "inline-flex", alignItems: "center", gap: 12, padding: "12px 26px", borderRadius: 99, border: `1.5px solid ${c}66`, background: `${c}22`, color: c, fontSize: size, fontWeight: 700, transform: `scale(${p}) translateY(${(1 - p) * 30}px)`, opacity: clamp(p * 2), fontFamily: F, whiteSpace: "nowrap" }}>{children}</div>;
};

const Layout: React.FC<{ children: React.ReactNode; row?: boolean }> = ({ children, row = true }) => {
  const V = useV();
  return <AbsoluteFill style={{ padding: V ? "250px 190px 500px 70px" : "40px 110px 200px", flexDirection: V && row ? "column" : row ? "row" : "column", gap: V ? 40 : 70, alignItems: "center", justifyContent: "center", fontFamily: F }}>{children}</AbsoluteFill>;
};

const Ring: React.FC<{ d: number; c?: string }> = ({ d, c = "#9fe8ff" }) => {
  const p = ease(clamp((useCurrentFrame() - d) / 26));
  return <div style={{ position: "absolute", left: "50%", top: "50%", width: 300 + p * 1500, height: 300 + p * 1500, marginLeft: -(150 + p * 750), marginTop: -(150 + p * 750), borderRadius: 999, border: `${6 * (1 - p) + 1}px solid ${c}`, opacity: (1 - p) * 0.8 }} />;
};

const Counter: React.FC<{ to: number; d: number; len?: number; suffix?: string; size: number; dec?: number }> = ({ to, d, len = 22, suffix = "", size, dec = 0 }) => {
  const f = useCurrentFrame();
  const v = to * ease(clamp((f - d) / len));
  return <span style={{ fontSize: size, fontWeight: 900, fontFamily: F, letterSpacing: -size * 0.04, fontVariantNumeric: "tabular-nums", background: "linear-gradient(180deg,#fff,#9fe8ff)", WebkitBackgroundClip: "text", color: "transparent" }}>{v.toFixed(dec)}{suffix}</span>;
};

/* ---------- escenas ---------- */
type SP = { dur: number };

const SHook: React.FC<SP> = ({ dur }) => {
  const V = useV();
  const f = useCurrentFrame();
  const on = Math.round(dur * 0.58);
  const lit = ease(clamp((f - on) / 8));
  const sz = V ? 112 : 100;
  const zoom = interpolate(f, [on, dur], [1, 1.45], { extrapolateLeft: "clamp", easing: Easing.in(Easing.cubic) });
  return (
    <Layout row={false}>
      <div style={{ textAlign: "center", maxWidth: V ? 900 : 1500 }}>
        <W t="¿Sabías" d={2} size={sz} /><W t="que" d={5} size={sz} /><W t="la pantalla" d={8} size={sz} /><W t="de tu" d={11} size={sz} /><W t="Mac" d={14} size={sz} grad />
        <div style={{ height: 14 }} />
        <W t="puede" d={Math.round(dur * 0.34)} size={sz * 0.7} color="#cfd4ff" weight={700} /><W t="hacer" d={Math.round(dur * 0.4)} size={sz * 0.7} color="#cfd4ff" weight={700} /><W t="mucho más" d={Math.round(dur * 0.47)} size={sz * 0.85} grad />
      </div>
      <div style={{ width: V ? 780 : 640, aspectRatio: "16/10", transform: `scale(${zoom})`, opacity: ease(clamp((f - 10) / 12)) }}>
        <Glass style={{ width: "100%", height: "100%", position: "relative", background: "#02030a" }}>
          <Img src={staticFile("hero.jpg")} style={{ width: "100%", height: "100%", objectFit: "cover", opacity: lit, filter: `brightness(${0.6 + lit * 0.5}) blur(${(1 - lit) * 10}px)` }} />
          {lit < 1 && <div style={{ position: "absolute", inset: 0, display: "flex", alignItems: "center", justifyContent: "center", fontSize: 90, color: "#2a2f55", opacity: 1 - lit }}>⏻</div>}
          <div style={{ position: "absolute", inset: 0, background: "linear-gradient(120deg, transparent 40%, rgba(255,255,255,.28) 50%, transparent 60%)", transform: `translateX(${interpolate(f, [on, on + 20], [-120, 120], { extrapolateLeft: "clamp", extrapolateRight: "clamp" })}%)` }} />
        </Glass>
      </div>
    </Layout>
  );
};

const SOff: React.FC<SP> = ({ dur }) => {
  const V = useV();
  const f = useCurrentFrame();
  const stamp = usePop(Math.round(dur * 0.62), { damping: 7, stiffness: 200, mass: 0.7 });
  const shake = f > dur * 0.62 && f < dur * 0.62 + 8 ? Math.sin(f * 7) * 14 : 0;
  return (
    <Layout>
      <Shot src="hero.jpg" from="l" style={{ width: V ? 840 : 1000, aspectRatio: "3214/2078", filter: "brightness(.85)" }} />
      <div style={{ position: "relative", transform: `translateX(${shake}px)` }}>
        <Chip d={4} c="#ffd27a">MONITOR EXTERNO ✓</Chip>
        <div style={{ height: 24 }} />
        <Glass style={{ width: V ? 620 : 560, aspectRatio: "16/10", background: "#000", display: "flex", alignItems: "center", justifyContent: "center", color: "#33385f", fontSize: 110 }}>⏻</Glass>
        <div style={{ position: "absolute", left: "50%", top: "62%", transform: `translate(-50%,-50%) rotate(-9deg) scale(${0.3 + stamp * 0.7})`, opacity: clamp(stamp * 2), border: "8px solid #ff5b6e", color: "#ff5b6e", fontSize: V ? 80 : 74, fontWeight: 900, padding: "6px 30px", borderRadius: 18, letterSpacing: 3, background: "rgba(8,0,10,.7)" }}>APAGADA</div>
      </div>
    </Layout>
  );
};

const SName: React.FC<SP> = ({ dur }) => {
  const V = useV();
  const f = useCurrentFrame();
  const p = usePop(2, { damping: 8, stiffness: 150, mass: 0.9 });
  const name = "Glanceify";
  const hit = Math.round(dur * 0.12);
  return (
    <AbsoluteFill>
      <Ring d={hit} /><Ring d={hit + 6} c="#b9a6ff" /><Ring d={hit + 12} c="#ff9ad5" />
      <Layout row={false}>
        <Img src={staticFile("icon.png")} style={{ width: V ? 460 : 420, height: V ? 460 : 420, transform: `scale(${p}) rotate(${(1 - p) * -25}deg)`, filter: `drop-shadow(0 30px 70px rgba(120,80,255,.8))` }} />
        <div style={{ display: "flex" }}>
          {name.split("").map((c, i) => { const q = usePop(Math.round(dur * 0.22) + i * 2, { damping: 8, stiffness: 190, mass: 0.6 }); return <span key={i} style={{ fontSize: V ? 150 : 180, fontWeight: 900, color: "#fff", letterSpacing: -6, transform: `translateY(${(1 - q) * 90}px) scale(${0.6 + 0.4 * q})`, opacity: clamp(q * 2), display: "inline-block" }}>{c}</span>; })}
        </div>
        <div style={{ display: "flex", gap: 16, flexWrap: "wrap", justifyContent: "center" }}>
          <Chip d={Math.round(dur * BEATS[1])}>Liquid Glass</Chip><Chip d={Math.round(dur * BEATS[2])} c="#b9a6ff">macOS 26</Chip><Chip d={Math.round(dur * 0.84)} c="#ff9ad5">Gratis</Chip>
        </div>
      </Layout>
      {f < 0 && null}
    </AbsoluteFill>
  );
};

const SHero: React.FC<SP> = ({ dur }) => {
  const V = useV();
  const f = useCurrentFrame();
  const p = usePop(3, { damping: 14, stiffness: 80, mass: 1 });
  const ry = interpolate(f, [0, dur], [-14, 12]), rx = interpolate(f, [0, dur], [8, -4]);
  return (
    <Layout row={false}>
      <div style={{ perspective: 1800 }}>
        <div style={{ width: V ? 820 : 1040, aspectRatio: "3214/2078", transform: `scale(${0.7 + 0.3 * p}) rotateY(${ry}deg) rotateX(${rx}deg)`, opacity: clamp(p * 2) }}>
          <Glass style={{ width: "100%", height: "100%", boxShadow: "0 60px 140px rgba(40,20,200,.7)" }}><Img src={staticFile("hero.jpg")} style={{ width: "100%", height: "100%", objectFit: "cover" }} /></Glass>
        </div>
      </div>
      <div style={{ display: "flex", gap: 16, flexWrap: "wrap", justifyContent: "center" }}>
        <Chip d={Math.round(dur * BEATS[0])}>Dashboard en vivo</Chip><Chip d={Math.round(dur * BEATS[1])} c="#b9a6ff">Pantalla integrada</Chip><Chip d={Math.round(dur * BEATS[2])} c="#ff9ad5">Nativo en SwiftUI</Chip>
      </div>
    </Layout>
  );
};

const SWidgets: React.FC<SP> = ({ dur }) => {
  const V = useV();
  const d = (i: number) => Math.round(dur * [0.05, 0.2, 0.36, 0.52][i]);
  const h = V ? 640 : 700;
  return (
    <Layout>
      <div style={{ display: "flex", flexDirection: "column", gap: 28, alignItems: "center" }}>
        <Shot src="widget-clock.png" from="u" delay={d(0)} style={{ width: V ? 800 : 880, aspectRatio: "2085/655" }} />
        <div style={{ display: "flex", gap: 24 }}>
          <Shot src="widget-messages.png" from="d" delay={d(1)} style={{ height: V ? 520 : 560, aspectRatio: "376/1042", objectPosition: "top" }} />
          <Shot src="widget-calendar.png" from="d" delay={d(2)} style={{ height: V ? 520 : 560, aspectRatio: "375/1042" }} />
          <Shot src="widget-todos.png" from="r" delay={d(3)} style={{ height: V ? 520 : 560, aspectRatio: "526/748" }} />
        </div>
      </div>
      <div style={{ display: "flex", flexWrap: "wrap", gap: 18, maxWidth: V ? 800 : 520, justifyContent: "center", alignContent: "center", minHeight: h * 0.2 }}>
        <Chip d={d(0) + 4} size={44}>Reloj</Chip><Chip d={d(1) + 4} c="#b9a6ff" size={44}>Mensajes</Chip><Chip d={d(2) + 4} c="#ff9ad5" size={44}>Calendario</Chip><Chip d={d(3) + 4} c="#7affc1" size={44}>Pendientes</Chip>
      </div>
    </Layout>
  );
};

const Pulse: React.FC<{ c: string }> = ({ c }) => { const f = useCurrentFrame(); return <span style={{ width: 20, height: 20, borderRadius: 99, background: c, boxShadow: `0 0 ${10 + Math.abs(Math.sin(f / 6)) * 22}px ${c}`, display: "inline-block" }} />; };
const SAgents: React.FC<SP> = ({ dur }) => {
  const V = useV();
  const f = useCurrentFrame();
  return (
    <Layout>
      <div style={{ position: "relative" }}>
        <Ring d={6} c="#7affc1" /><Ring d={20} c="#7affc1" />
        <Shot src="widget-agents.png" from="z" delay={2} style={{ height: V ? 700 : 820, aspectRatio: "575/621" }} />
      </div>
      <div style={{ display: "flex", flexDirection: "column", gap: 22, alignItems: V ? "center" : "flex-start" }}>
        <Chip d={Math.round(dur * BEATS[0])} size={46} c="#ffffff"><Pulse c="#7affc1" /> Claude Code · trabajando</Chip>
        <Chip d={Math.round(dur * BEATS[1])} size={46} c="#ffffff"><Pulse c="#ffd27a" /> Antigravity · te espera</Chip>
        <Chip d={Math.round(dur * BEATS[2])} size={46} c="#ffffff"><Pulse c="#7affc1" /> Codex · trabajando</Chip>
        {f < 0 && null}
      </div>
    </Layout>
  );
};

const Eq: React.FC = () => {
  const f = useCurrentFrame();
  return <div style={{ display: "flex", gap: 10, alignItems: "flex-end", height: 160 }}>{Array.from({ length: 18 }).map((_, i) => <div key={i} style={{ width: 16, borderRadius: 8, height: 30 + Math.abs(Math.sin(f / 5 + i * 0.7) * Math.cos(f / 9 + i)) * 130, background: `linear-gradient(180deg,#9fe8ff,#7a5cff)` }} />)}</div>;
};
const SAudio: React.FC<SP> = ({ dur }) => {
  const V = useV();
  return (
    <Layout row={false}>
      <Shot src="widget-volume-mixer.png" from="l" delay={3} style={{ width: V ? 880 : 900, aspectRatio: "1088/497" }} />
      <Eq />
      <div style={{ display: "flex", gap: 16 }}><Chip d={Math.round(dur * BEATS[1])} size={42}>Volumen por app</Chip><Chip d={Math.round(dur * BEATS[2])} c="#ff9ad5" size={42}>Letras sincronizadas</Chip></div>
    </Layout>
  );
};

const SMetrics: React.FC<SP> = ({ dur }) => {
  const V = useV();
  return (
    <Layout>
      <Shot src="widget-resources.png" from="r" delay={2} style={{ height: V ? 760 : 840, aspectRatio: "578/1280" }} />
      <div style={{ textAlign: "center" }}>
        <div style={{ display: "flex", alignItems: "baseline", justifyContent: "center", gap: 10 }}><Counter to={2} d={6} len={26} size={V ? 360 : 340} /><span style={{ fontSize: 90, fontWeight: 800, color: "#cfd4ff" }}>% CPU</span></div>
        <div style={{ display: "flex", gap: 14, justifyContent: "center", marginTop: 20, flexWrap: "wrap" }}>
          <Chip d={Math.round(dur * BEATS[1])} size={40}>Procesador</Chip><Chip d={Math.round(dur * BEATS[2])} c="#b9a6ff" size={40}>Memoria</Chip><Chip d={Math.round(dur * 0.82)} c="#ff9ad5" size={40}>Temperaturas</Chip>
        </div>
      </div>
    </Layout>
  );
};

const SPrivate: React.FC<SP> = ({ dur }) => {
  const V = useV();
  const f = useCurrentFrame();
  const dash = (1 - ease(clamp((f - 4) / 26))) * 600;
  const sz = V ? 120 : 130;
  return (
    <Layout row={false}>
      <svg width={V ? 360 : 330} height={V ? 360 : 330} viewBox="0 0 100 100" fill="none" stroke="#7affc1" strokeWidth="3.2" strokeLinecap="round" strokeLinejoin="round" style={{ filter: "drop-shadow(0 0 28px #7affc1aa)" }}>
        <path d="M50 8 L84 20 V48 C84 70 68 84 50 92 C32 84 16 70 16 48 V20 Z" strokeDasharray="600" strokeDashoffset={dash} />
        <rect x="36" y="46" width="28" height="22" rx="4" strokeDasharray="600" strokeDashoffset={dash} /><path d="M41 46 V39 a9 9 0 0 1 18 0 V46" strokeDasharray="600" strokeDashoffset={dash} />
      </svg>
      <div style={{ textAlign: "center" }}><W t="Rápido." d={Math.round(dur * BEATS[0])} size={sz} /><W t="Fluido." d={Math.round(dur * BEATS[1])} size={sz} grad /><W t="Privado." d={Math.round(dur * BEATS[2])} size={sz} color="#7affc1" /></div>
      <Chip d={Math.round(dur * 0.8)} c="#7affc1" size={40}>100 % local · todo se queda en tu Mac</Chip>
    </Layout>
  );
};

const Confetti: React.FC<{ d: number }> = ({ d }) => {
  const f = useCurrentFrame() - d;
  if (f < 0) return null;
  const cols = ["#9fe8ff", "#b9a6ff", "#ff9ad5", "#7affc1", "#ffd27a"];
  return <AbsoluteFill>{Array.from({ length: 60 }).map((_, i) => { const a = rnd(i) * Math.PI * 2, v = 14 + rnd(i + 2) * 26; const x = Math.cos(a) * v * f * 0.9, y = Math.sin(a) * v * f * 0.9 + f * f * 0.5; return <div key={i} style={{ position: "absolute", left: "50%", top: "46%", width: 16, height: 26, background: cols[i % 5], transform: `translate(${x}px, ${y}px) rotate(${f * (8 + i % 9)}deg)`, opacity: clamp(1 - f / 46) }} />; })}</AbsoluteFill>;
};
const SOpen: React.FC<SP> = ({ dur }) => {
  const V = useV();
  const f = useCurrentFrame();
  const slam = Math.round(dur * 0.12);
  const sh = f > slam && f < slam + 7 ? Math.sin(f * 8) * 12 : 0;
  const sz = V ? 190 : 230;
  const stamp = usePop(Math.round(dur * 0.6), { damping: 7, stiffness: 200, mass: 0.7 });
  return (
    <AbsoluteFill>
      <Confetti d={slam + 2} />
      <Layout row={false}>
        <div style={{ textAlign: "center", transform: `translateX(${sh}px)` }}><W t="OPEN" d={slam} size={sz} /><br /><W t="SOURCE" d={slam + 5} size={sz} grad /></div>
        <div style={{ display: "flex", gap: 18, flexWrap: "wrap", justifyContent: "center" }}>
          <Chip d={Math.round(dur * 0.4)} size={52} c="#7affc1">100 % GRATIS</Chip><Chip d={Math.round(dur * 0.5)} size={52} c="#ffd27a">SIN CONDICIONES</Chip>
        </div>
        <div style={{ transform: `rotate(-4deg) scale(${0.3 + 0.7 * stamp})`, opacity: clamp(stamp * 2), border: "6px solid #9fe8ff", color: "#9fe8ff", fontFamily: MONO, fontSize: 64, fontWeight: 800, padding: "8px 36px", borderRadius: 14 }}>LICENCIA MIT</div>
      </Layout>
    </AbsoluteFill>
  );
};

const SContrib: React.FC<SP> = ({ dur }) => {
  const V = useV();
  const f = useCurrentFrame();
  const draw = (a: number, l = 600) => (1 - ease(clamp((f - a) / 24))) * l;
  const heart = 1 + Math.abs(Math.sin(f / 5)) * 0.18;
  return (
    <Layout row={false}>
      <svg width={V ? 840 : 1100} height={V ? 420 : 400} viewBox="0 0 800 300" fill="none" strokeWidth="6" strokeLinecap="round">
        <path d="M30 150 H770" stroke="#9fe8ff" strokeDasharray="800" strokeDashoffset={draw(2, 800)} />
        <path d="M200 150 C250 150 250 60 300 60 H500 C550 60 550 150 600 150" stroke="#b9a6ff" strokeDasharray="800" strokeDashoffset={draw(10, 800)} />
        <path d="M120 150 C170 150 170 240 220 240 H420 C470 240 470 150 520 150" stroke="#ff9ad5" strokeDasharray="800" strokeDashoffset={draw(18, 800)} />
        {[[30, 150, "#9fe8ff"], [200, 150, "#9fe8ff"], [300, 60, "#b9a6ff"], [500, 60, "#b9a6ff"], [220, 240, "#ff9ad5"], [420, 240, "#ff9ad5"], [600, 150, "#9fe8ff"], [770, 150, "#9fe8ff"]].map(([x, y, c], i) => <circle key={i} cx={x as number} cy={y as number} r={interpolate(f, [24 + i * 3, 32 + i * 3], [0, 14], { extrapolateLeft: "clamp", extrapolateRight: "clamp" })} fill={c as string} />)}
      </svg>
      <div style={{ fontSize: V ? 56 : 120, fontWeight: 900, textAlign: "center", color: "#fff", display: "flex", alignItems: "center", gap: 26 }}>
        <span style={{ display: "inline-block", transform: `scale(${heart})`, color: "#ff5b8a" }}>♥</span> Aportar es bienvenido
      </div>
      <div style={{ display: "flex", gap: 14, flexWrap: "wrap", justifyContent: "center" }}>
        <Chip d={Math.round(dur * BEATS[0])} size={40}>Issues</Chip><Chip d={Math.round(dur * BEATS[1])} c="#b9a6ff" size={40}>Pull requests</Chip><Chip d={Math.round(dur * BEATS[2])} c="#ff9ad5" size={40}>Ideas</Chip>
      </div>
    </Layout>
  );
};

const SOutro: React.FC<SP> = ({ dur }) => {
  const V = useV();
  const f = useCurrentFrame();
  const url = "github.com/BclayDrius/glanceify";
  const n = Math.floor(clamp((f - 18) / 22) * url.length);
  const star = 1 + Math.abs(Math.sin(f / 7)) * 0.07;
  const sweep = interpolate(f, [6, 30], [-60, 160], { extrapolateRight: "clamp" });
  return (
    <AbsoluteFill>
      <Ring d={3} /><Ring d={9} c="#ff9ad5" />
      <Layout row={false}>
        <div style={{ position: "relative", overflow: "hidden", borderRadius: 100 }}>
          <Img src={staticFile("icon.png")} style={{ width: V ? 340 : 230, height: V ? 340 : 230, transform: `scale(${usePop(2, { damping: 9, stiffness: 140, mass: 0.8 })})` }} />
          <div style={{ position: "absolute", inset: 0, background: "linear-gradient(110deg, transparent 40%, rgba(255,255,255,.7) 50%, transparent 60%)", transform: `translateX(${sweep}%)` }} />
        </div>
        <div style={{ textAlign: "center" }}><W t="Glanceify" d={8} size={V ? 160 : 150} /></div>
        <div style={{ fontFamily: MONO, fontSize: V ? 44 : 58, color: "#fff", background: "rgba(255,255,255,.1)", border: "1.5px solid rgba(255,255,255,.3)", padding: "16px 34px", borderRadius: 22 }}>{url.slice(0, n)}<span style={{ opacity: f % 14 < 7 ? 1 : 0 }}>▌</span></div>
        <div style={{ display: "flex", gap: 16, flexWrap: "wrap", justifyContent: "center", alignItems: "center" }}>
          <div style={{ transform: `scale(${star})`, fontSize: 46, color: "#ffd27a", fontWeight: 800 }}>★ Dale una estrella</div>
          <Chip d={Math.round(dur * 0.55)} c="#7affc1" size={38}>Código abierto · Gratis</Chip>
        </div>
        <div style={{ fontSize: 38, color: "#b9bfe8", opacity: useIn(Math.round(dur * 0.62)) }}>Creado por Barclay Leach</div>
      </Layout>
    </AbsoluteFill>
  );
};

/* ---------- subtítulos palabra por palabra ---------- */
const Subs: React.FC<{ lines: Line[] }> = ({ lines }) => {
  const V = useV();
  const f = useCurrentFrame() / FPS;
  const L = lines.find((l) => f >= l.start - 0.05 && f < l.start + l.dur + 0.2);
  if (!L) return null;
  const words = L.text.replace(/[¿?¡!]/g, (m) => m).split(/\s+/);
  const tot = words.reduce((a, w) => a + w.length + 2, 0);
  let acc = 0; const ts = words.map((w) => { const s = acc / tot; acc += w.length + 2; return L.start + s * L.dur; });
  let cur = 0; ts.forEach((t, i) => { if (f >= t) cur = i; });
  const g = Math.floor(cur / 4) * 4;
  const grp = words.slice(g, g + 4);
  return (
    <AbsoluteFill style={{ justifyContent: "flex-end", alignItems: "center", paddingBottom: V ? 540 : 46 }}>
      <div style={{ display: "flex", gap: 0, padding: "12px 28px", borderRadius: 22, background: "rgba(6,8,22,.55)", backdropFilter: "blur(12px)", border: "1px solid rgba(255,255,255,.18)", fontFamily: F, fontSize: V ? 54 : 46, fontWeight: 800 }}>
        {grp.map((w, i) => <span key={g + i} style={{ marginRight: 24, color: g + i === cur ? "#9fe8ff" : "#fff", transform: g + i === cur ? "scale(1.06)" : "none", display: "inline-block" }}>{w}</span>)}
      </div>
    </AbsoluteFill>
  );
};

/* ---------- ensamblado ---------- */
type Item = { line: string; part?: [number, number]; scene: string; kind: Kind; hue: number };
const SC: Record<string, React.FC<SP>> = { SHook, SOff, SName, SHero, SWidgets, SAgents, SAudio, SMetrics, SPrivate, SOpen, SContrib, SOutro };

export const MAIN: Item[] = [
  { line: "h1", scene: "SHook", kind: "none", hue: 262 },
  { line: "m2", scene: "SOff", kind: "glitch", hue: 345 },
  { line: "m3", scene: "SName", kind: "circle", hue: 262 },
  { line: "m4", scene: "SHero", kind: "slideL", hue: 200 },
  { line: "m5", scene: "SWidgets", kind: "wipeUp", hue: 290 },
  { line: "m6", scene: "SAgents", kind: "zoom", hue: 150 },
  { line: "m7", scene: "SAudio", kind: "slideR", hue: 215 },
  { line: "m8", scene: "SMetrics", kind: "flash", hue: 260 },
  { line: "m9", scene: "SPrivate", kind: "circle", hue: 160 },
  { line: "m10", scene: "SOpen", kind: "glitch", hue: 300 },
  { line: "m11", scene: "SContrib", kind: "slideL", hue: 225 },
  { line: "m12", scene: "SOutro", kind: "zoom", hue: 262 },
];
export const SOCIAL: Item[] = [
  { line: "h1", scene: "SHook", kind: "none", hue: 262 },
  { line: "s2", part: [0, 0.4], scene: "SName", kind: "flash", hue: 262 },
  { line: "s2", part: [0.4, 1], scene: "SHero", kind: "glitch", hue: 200 },
  { line: "s3", scene: "SWidgets", kind: "wipeUp", hue: 290 },
  { line: "s4", part: [0, 0.34], scene: "SAgents", kind: "slideL", hue: 150 },
  { line: "s4", part: [0.34, 0.68], scene: "SAudio", kind: "zoom", hue: 215 },
  { line: "s4", part: [0.68, 1], scene: "SMetrics", kind: "circle", hue: 260 },
  { line: "s5", scene: "SPrivate", kind: "glitch", hue: 160 },
  { line: "s6", part: [0, 0.55], scene: "SOpen", kind: "flash", hue: 300 },
  { line: "s6", part: [0.55, 1], scene: "SContrib", kind: "slideR", hue: 225 },
  { line: "s7", scene: "SOutro", kind: "zoom", hue: 262 },
];

export const Show: React.FC<{ timing: Timing; items: Item[]; vertical: boolean; audio: string }> = ({ timing, items, vertical, audio }) => {
  const GAP = 0.28;
  const L = (id: string) => timing.lines.find((l) => l.id === id)!;
  const startOf = (i: number) => {
    const it = items[i]; const l = L(it.line); const [a] = it.part ?? [0, 1];
    return i === 0 ? 0 : (l.start - GAP + (l.dur + GAP) * a) * FPS;
  };
  return (
    <VCtx.Provider value={vertical}>
      <AbsoluteFill style={{ background: "#060816" }}>
        <Audio src={staticFile(audio)} />
        {items.map((it, i) => {
          const from = Math.round(startOf(i));
          const end = i + 1 < items.length ? Math.round(startOf(i + 1)) + T : Math.round(timing.total * FPS);
          const Cmp = SC[it.scene];
          return <Scene key={i} from={from} dur={end - from} kind={it.kind} hue={it.hue}><Cmp dur={end - from} /></Scene>;
        })}
        <Subs lines={timing.lines} />
      </AbsoluteFill>
    </VCtx.Provider>
  );
};
