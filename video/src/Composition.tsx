import React from "react";
import { AbsoluteFill, Audio, Img, Sequence, interpolate, spring, staticFile, useCurrentFrame, useVideoConfig } from "remotion";

export const FPS = 30;
export const TOTAL = 54 * FPS;
const s = (sec: number) => Math.round(sec * FPS);

const F = "-apple-system, BlinkMacSystemFont, 'SF Pro Display', system-ui, sans-serif";

const Aurora: React.FC = () => {
  const f = useCurrentFrame();
  const t = f / FPS;
  return (
    <AbsoluteFill style={{ background: "#07091a" }}>
      <AbsoluteFill style={{ background: `radial-gradient(900px 700px at ${20 + Math.sin(t / 3) * 8}% ${10 + Math.cos(t / 4) * 6}%, #5b3df5 0, transparent 60%), radial-gradient(800px 600px at ${85 + Math.cos(t / 3) * 6}% ${25 + Math.sin(t / 5) * 8}%, #10b6d8 0, transparent 55%), radial-gradient(700px 500px at 50% 105%, #d946a8 0, transparent 60%)`, opacity: 0.9 }} />
    </AbsoluteFill>
  );
};

const Fade: React.FC<{ dur: number; children: React.ReactNode }> = ({ dur, children }) => {
  const f = useCurrentFrame();
  const o = interpolate(f, [0, 10, dur - 10, dur], [0, 1, 1, 0], { extrapolateLeft: "clamp", extrapolateRight: "clamp" });
  return <AbsoluteFill style={{ opacity: o }}>{children}</AbsoluteFill>;
};

const Caption: React.FC<{ small?: string; big: string; delay?: number }> = ({ small, big, delay = 0 }) => {
  const f = useCurrentFrame();
  const { fps, width } = useVideoConfig();
  const p = spring({ frame: f - delay, fps, config: { damping: 200 } });
  const vertical = width < 1200;
  return (
    <div style={{ opacity: p, transform: `translateY(${(1 - p) * 30}px)`, fontFamily: F, color: "#fff" }}>
      {small && <div style={{ fontSize: vertical ? 34 : 28, letterSpacing: 4, textTransform: "uppercase", color: "#9fe8ff", marginBottom: 14 }}>{small}</div>}
      <div style={{ fontSize: vertical ? 92 : 84, fontWeight: 800, lineHeight: 1.03, letterSpacing: -2 }}>{big}</div>
    </div>
  );
};

const Glass: React.FC<{ children: React.ReactNode; style?: React.CSSProperties }> = ({ children, style }) => (
  <div style={{ borderRadius: 36, border: "1.5px solid rgba(255,255,255,.28)", background: "rgba(255,255,255,.07)", boxShadow: "0 40px 120px rgba(20,10,120,.55), inset 0 1px 0 rgba(255,255,255,.35)", overflow: "hidden", ...style }}>{children}</div>
);

const Shot: React.FC<{ src: string; delay?: number; zoom?: [number, number]; style?: React.CSSProperties }> = ({ src, delay = 0, zoom = [1, 1.06], style }) => {
  const f = useCurrentFrame();
  const { fps, durationInFrames } = useVideoConfig();
  const p = spring({ frame: f - delay, fps, config: { damping: 18, stiffness: 90 } });
  const z = interpolate(f, [0, 300], zoom, { extrapolateRight: "clamp" });
  return (
    <Glass style={{ transform: `scale(${(0.92 + 0.08 * p) * z})`, opacity: p, ...style }}>
      <Img src={staticFile(src)} style={{ display: "block", width: "100%", height: "100%", objectFit: "cover" }} />
    </Glass>
  );
};

export const Intro: React.FC = () => {
  const { width } = useVideoConfig();
  const V = width < 1200;
  const pad = V ? 70 : 110;
  const Box: React.FC<{ children: React.ReactNode }> = ({ children }) => (
    <AbsoluteFill style={{ padding: pad, flexDirection: V ? "column" : "row", gap: 60, alignItems: "center", justifyContent: "center" }}>{children}</AbsoluteFill>
  );
  return (
    <AbsoluteFill style={{ fontFamily: F }}>
      <Aurora />
      <Audio src={staticFile("voz.wav")} />

      {/* 1. El problema */}
      <Sequence from={0} durationInFrames={s(7.6)}>
        <Fade dur={s(7.6)}>
          <Box>
            <div style={{ flex: 1 }}><Caption small="Tu escritorio" big="Un monitor externo. Y esa pantalla, apagada." /></div>
            <Glass style={{ flex: 1, width: V ? "100%" : undefined, aspectRatio: "16/10", background: "#000", opacity: 0.9, display: "flex", alignItems: "center", justifyContent: "center", color: "#444", fontSize: 40 }}>⏻</Glass>
          </Box>
        </Fade>
      </Sequence>

      {/* 2. Nombre */}
      <Sequence from={s(7.4)} durationInFrames={s(6.8)}>
        <Fade dur={s(6.8)}>
          <Box>
            <Img src={staticFile("icon.png")} style={{ width: V ? 420 : 380, height: V ? 420 : 380 }} />
            <div><Caption small="Presentamos" big="Glanceify" /><div style={{ color: "#c9c2ff", fontSize: 40, marginTop: 20 }}>Liquid Glass nativo · macOS 26</div></div>
          </Box>
        </Fade>
      </Sequence>

      {/* 3. Dashboard completo */}
      <Sequence from={s(14)} durationInFrames={s(9.3)}>
        <Fade dur={s(9.3)}>
          <AbsoluteFill style={{ padding: V ? 50 : 60, alignItems: "center", justifyContent: "center", gap: 28 }}>
            <Caption big="Todo a la vista." delay={10} />
            <Shot src="hero.jpg" style={{ height: V ? 760 : 800, aspectRatio: "3214/2078" }} />
          </AbsoluteFill>
        </Fade>
      </Sequence>

      {/* 4. Agentes */}
      <Sequence from={s(23)} durationInFrames={s(8.5)}>
        <Fade dur={s(8.5)}>
          <Box>
            <div style={{ flex: 1 }}><Caption small="Agentes de IA" big="Quién trabaja. Quién te espera." /></div>
            <Shot src="widget-agents.png" style={{ height: V ? 760 : 820, aspectRatio: "575/621" }} />
          </Box>
        </Fade>
      </Sequence>

      {/* 5. Volumen, letras, métricas */}
      <Sequence from={s(31.2)} durationInFrames={s(7.8)}>
        <Fade dur={s(7.8)}>
          <Box>
            <div style={{ flex: 1 }}><Caption small="Control total" big="Volumen por app. Métricas en vivo." /></div>
            <div style={{ display: "flex", flexDirection: V ? "column" : "row", gap: 30, alignItems: "center" }}>
              <Shot src="widget-volume-mixer.png" style={{ width: V ? 880 : 640, aspectRatio: "1088/497" }} />
              <Shot src="widget-resources.png" delay={10} style={{ height: V ? 820 : 760, aspectRatio: "578/1280" }} />
            </div>
          </Box>
        </Fade>
      </Sequence>

      {/* 6. Ligero y privado */}
      <Sequence from={s(38.8)} durationInFrames={s(5.6)}>
        <Fade dur={s(5.6)}>
          <Box>
            <div style={{ textAlign: "center" }}>
              <div style={{ fontSize: V ? 280 : 260, fontWeight: 900, color: "#fff", letterSpacing: -8, lineHeight: 1 }}>≈2<span style={{ fontSize: "0.4em" }}> % CPU</span></div>
              <Caption small="100 % local" big="Privado. Ligero." delay={14} />
            </div>
          </Box>
        </Fade>
      </Sequence>

      {/* 7. Cierre */}
      <Sequence from={s(44)} durationInFrames={TOTAL - s(44)}>
        <Fade dur={TOTAL - s(44)}>
          <Box>
            <Img src={staticFile("icon.png")} style={{ width: V ? 300 : 300, height: V ? 300 : 300 }} />
            <div>
              <Caption small="Gratis · Código abierto · MIT" big="Glanceify" />
              <div style={{ color: "#eef1ff", fontSize: 40, marginTop: 22 }}>github.com/BclayDrius/glanceify</div>
              <div style={{ color: "#a9b0d6", fontSize: 32, marginTop: 10 }}>Creado por Barclay Leach</div>
            </div>
          </Box>
        </Fade>
      </Sequence>
    </AbsoluteFill>
  );
};
