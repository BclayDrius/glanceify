// Landing page generator for Glanceify. Zero dependencies: `node site/build.mjs`
// Outputs site/dist/<theme>/<lang>/index.html for three themes: glass (canonical), barclayleach, cernext.
import { mkdirSync, writeFileSync, cpSync, existsSync, rmSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const dist = join(root, "site", "dist");
const REPO = "https://github.com/BclayDrius/glanceify";

const THEMES = {
  glass: {
    base: "https://bclaydrius.github.io/glanceify",
    path: (lang) => `/${lang}/`,
    assets: "../assets/",
    fonts: "",
    brand: "Glanceify",
    ogImage: "/assets/hero.jpg",
  },
  barclayleach: {
    base: "https://barclayleach.com",
    path: (lang) => `/${lang}/glanceify/`,
    assets: "/glanceify-assets/",
    brand: "Barclay Leach",
    ogImage: "/glanceify-assets/hero.jpg",
  },
  cernext: {
    base: "https://cernextec.com",
    path: (lang) => `/${lang}/glanceify`,
    assets: "/glanceify-assets/",
    brand: "Cernext",
    ogImage: "/glanceify-assets/hero.jpg",
  },
};

const T = {
  en: {
    title: "Glanceify — Use your MacBook's built-in screen as a live dashboard | Free & open source",
    desc: "Glanceify turns the MacBook screen you leave open next to an external monitor into a live Liquid Glass dashboard: AI agents, messages, mail, calendar, system stats, lyrics and per-app volume. Free, open source (MIT), macOS 26.",
    eyebrow: "Free · Open source · macOS 26",
    h1: "Your MacBook screen, finally useful.",
    lead: "Leave the lid open next to your external monitor and Glanceify fills the built-in display with a live Liquid Glass dashboard: your AI agents, messages, calendar, system stats and music — at about 2 % CPU.",
    cta1: "Get it on GitHub",
    cta2: "Watch the 1-minute tour",
    problemH: "Why people leave the lid open",
    problems: [
      ["Speakers & webcam", "Closing the lid mutes your setup. Open, the speakers and the camera stay where you want them."],
      ["Keep an eye on things", "A document, a timer, a chat — something you want in view while you work on the big screen."],
      ["Watch your AI agents", "Claude Code, Antigravity, Codex, Gemini: see who is working and who is waiting for you."],
      ["Ambient & clock", "Turn dead glass into a calm, wallpaper-aware clock and status board."],
    ],
    featH: "Everything you glance at, in one glass layout",
    feats: [
      ["Eight widgets, five layouts", "Clock, Agents, Messages, Mail, Calendar, To-dos, Resources, Temperatures — or write your own template in JSON."],
      ["Real Liquid Glass", "Built on the system glass effect with contrast computed from your wallpaper (text ≥ 4.5:1)."],
      ["AI agent monitor", "Live state and task lists for the coding agents you already run, with an optional copilot that drafts replies and never sends."],
      ["Per-app volume mixer", "Drag a bar for any app that is making sound. Volumes are remembered."],
      ["Synced lyrics", "Karaoke-style lyrics with on-device translation for what is playing."],
      ["Hardware control", "USB port power, night mode, RGB keyboard lights, fan curves, audio formats."],
      ["Private by design", "Local-first. No accounts, no analytics. One shortcut hides message content instantly."],
      ["Tiny & fast", "One process, zero dependencies, ~2 % CPU ambient. Stops when the screen sleeps."],
    ],
    howH: "Install in three commands",
    how: "Requires macOS 26 (Tahoe) and Xcode 26. Try it first with invented data using --demo.",
    faqH: "Frequently asked questions",
    faqs: [
      ["How do I use my MacBook screen as a second monitor dashboard?", "Install Glanceify and keep the lid open next to your external display. It automatically fills the built-in screen with the dashboard."],
      ["Does it work with Claude Code and other AI agents?", "Yes. It reads Claude Code's local session registry, Antigravity, Codex and more, and shows which agent is working or waiting for you."],
      ["Is it free and open source?", "Yes, MIT licensed, with zero third-party dependencies. The source is on GitHub."],
      ["Is my data safe?", "Everything runs locally. Mail shows headers only, and the optional AI copilot never sends messages on its own."],
      ["Is there a Windows version?", "A Windows edition is in progress and already in daily use by many people. The public release is coming."],
    ],
    authorH: "Made by Barclay Leach",
    author: "Glanceify is created and maintained by Barclay Leach, founder of Cernext. Open source under the MIT license.",
    rec: "Cernext recommends Glanceify",
    recText: "Glanceify is an open-source project created by our general manager and founder, Barclay Leach. It is a remarkably well-built solution — fluid, light on resources and genuinely useful — and we are proud to recommend it to every team that works with a second screen.",
    recBL: "Glanceify is my open-source project, built to solve a real daily annoyance. It is already used every day by many people, and a Windows edition is on the way.",
    other: "Español",
    nav: ["Features", "Install", "FAQ", "GitHub"],
  },
  es: {
    title: "Glanceify — Usa la pantalla de tu MacBook como dashboard en vivo | Gratis y código abierto",
    desc: "Glanceify convierte la pantalla de la MacBook que dejas abierta junto a un monitor externo en un dashboard Liquid Glass en vivo: agentes de IA, mensajes, correo, calendario, métricas, letras y volumen por app. Gratis, código abierto (MIT), macOS 26.",
    eyebrow: "Gratis · Código abierto · macOS 26",
    h1: "La pantalla de tu MacBook, por fin útil.",
    lead: "Deja la tapa abierta junto a tu monitor externo y Glanceify llena la pantalla integrada con un dashboard Liquid Glass en vivo: tus agentes de IA, mensajes, calendario, métricas y música, con alrededor de 2 % de CPU.",
    cta1: "Ver en GitHub",
    cta2: "Mira el recorrido de 1 minuto",
    problemH: "Por qué la gente deja la tapa abierta",
    problems: [
      ["Parlantes y cámara", "Cerrar la tapa apaga tu setup. Abierta, los parlantes y la cámara quedan donde los quieres."],
      ["Tener algo a la vista", "Un documento, un temporizador, un chat: algo que quieres ver mientras trabajas en la pantalla grande."],
      ["Vigilar tus agentes de IA", "Claude Code, Antigravity, Codex, Gemini: mira quién trabaja y quién te está esperando."],
      ["Ambiente y reloj", "Convierte el vidrio apagado en un reloj y tablero de estado que combina con tu fondo."],
    ],
    featH: "Todo lo que miras, en un solo diseño de vidrio",
    feats: [
      ["Ocho widgets, cinco plantillas", "Reloj, Agentes, Mensajes, Correo, Calendario, Pendientes, Recursos y Temperaturas, o crea tu plantilla en JSON."],
      ["Liquid Glass real", "Usa el efecto de vidrio del sistema, con contraste calculado desde tu fondo (texto ≥ 4,5:1)."],
      ["Monitor de agentes de IA", "Estado en vivo y lista de tareas de los agentes que ya usas; copiloto opcional que redacta respuestas y nunca envía."],
      ["Volumen por aplicación", "Arrastra una barra por cada app que suena. El volumen se recuerda."],
      ["Letras sincronizadas", "Letras tipo karaoke con traducción en tu propio equipo."],
      ["Control de hardware", "Energía por puerto USB, modo noche, luces RGB del teclado, ventiladores y formatos de audio."],
      ["Privado por diseño", "Todo local. Sin cuentas ni analítica. Un atajo oculta el contenido de los mensajes al instante."],
      ["Liviano y rápido", "Un proceso, cero dependencias, ~2 % de CPU en ambiente. Se detiene cuando la pantalla duerme."],
    ],
    howH: "Instálalo en tres comandos",
    how: "Requiere macOS 26 (Tahoe) y Xcode 26. Pruébalo antes con datos inventados usando --demo.",
    faqH: "Preguntas frecuentes",
    faqs: [
      ["¿Cómo uso la pantalla de mi MacBook como dashboard de segundo monitor?", "Instala Glanceify y deja la tapa abierta junto a tu pantalla externa. Llena la pantalla integrada automáticamente con el dashboard."],
      ["¿Funciona con Claude Code y otros agentes de IA?", "Sí. Lee el registro local de sesiones de Claude Code, Antigravity, Codex y más, y muestra qué agente trabaja o te espera."],
      ["¿Es gratis y de código abierto?", "Sí, licencia MIT y cero dependencias de terceros. El código está en GitHub."],
      ["¿Mis datos están seguros?", "Todo corre en local. Del correo solo se leen cabeceras y el copiloto de IA opcional nunca envía mensajes por su cuenta."],
      ["¿Hay versión para Windows?", "Hay una edición para Windows en desarrollo que ya usa a diario mucha gente. El lanzamiento público viene pronto."],
    ],
    authorH: "Creado por Barclay Leach",
    author: "Glanceify es creado y mantenido por Barclay Leach, fundador de Cernext. Código abierto bajo licencia MIT.",
    rec: "Cernext recomienda Glanceify",
    recText: "Glanceify es un proyecto de código abierto creado por nuestro gerente general y fundador, Barclay Leach. Es una solución muy bien lograda, fluida, ligera con los recursos y realmente útil, y nos enorgullece recomendarla a todo equipo que trabaje con una segunda pantalla.",
    recBL: "Glanceify es mi proyecto de código abierto, creado para resolver una molestia real del día a día. Ya lo usa a diario mucha gente y viene una edición para Windows.",
    other: "English",
    nav: ["Características", "Instalar", "Preguntas", "GitHub"],
  },
};

const CSS = {
  glass: `
:root{--bg:#07091a;--fg:#eef1ff;--mut:#a9b0d6;--acc:#7c6cff;--acc2:#18c1e8;--card:rgba(255,255,255,.08);--line:rgba(255,255,255,.18)}
*{box-sizing:border-box}html{scroll-behavior:smooth}
body{margin:0;font:17px/1.6 -apple-system,BlinkMacSystemFont,"SF Pro Text",system-ui,sans-serif;color:var(--fg);background:radial-gradient(1200px 700px at 15% -10%,#5b3df5 0,transparent 60%),radial-gradient(900px 600px at 95% 10%,#10b6d8 0,transparent 55%),#07091a;min-height:100vh}
a{color:inherit}.wrap{max-width:1120px;margin:0 auto;padding:0 24px}
header{display:flex;gap:20px;align-items:center;justify-content:space-between;padding:20px 0}
.logo{display:flex;gap:10px;align-items:center;font-weight:700;text-decoration:none}.logo img{width:34px;height:34px;border-radius:9px}
nav a{margin-left:18px;text-decoration:none;color:var(--mut)}nav a:hover{color:var(--fg)}
.eyebrow{display:inline-block;padding:6px 14px;border:1px solid var(--line);border-radius:99px;background:var(--card);backdrop-filter:blur(20px);font-size:13px;color:var(--mut)}
h1{font-size:clamp(40px,7vw,76px);line-height:1.02;letter-spacing:-.03em;margin:18px 0 16px;background:linear-gradient(120deg,#fff,#c9c2ff 45%,#8be9ff);-webkit-background-clip:text;background-clip:text;color:transparent}
h2{font-size:clamp(28px,4vw,42px);letter-spacing:-.02em;margin:0 0 24px}
.lead{font-size:20px;color:var(--mut);max-width:720px}
.cta{display:flex;gap:12px;flex-wrap:wrap;margin:28px 0}
.btn{padding:13px 22px;border-radius:99px;text-decoration:none;font-weight:600;border:1px solid var(--line);background:var(--card);backdrop-filter:blur(20px)}
.btn.p{background:linear-gradient(120deg,var(--acc),var(--acc2));border:0;color:#fff}
.shot{margin:24px 0 8px;border-radius:26px;border:1px solid var(--line);box-shadow:0 40px 120px rgba(40,30,160,.55);overflow:hidden;background:#000}
.shot img,.shot video{display:block;width:100%;height:auto}
section{padding:64px 0}
.grid{display:grid;gap:16px;grid-template-columns:repeat(auto-fit,minmax(250px,1fr))}
.card{padding:22px;border-radius:22px;background:var(--card);border:1px solid var(--line);backdrop-filter:blur(24px);box-shadow:inset 0 1px 0 rgba(255,255,255,.25)}
.card h3{margin:0 0 8px;font-size:18px}.card p{margin:0;color:var(--mut);font-size:15.5px}
pre{background:rgba(0,0,0,.45);border:1px solid var(--line);border-radius:16px;padding:18px;overflow:auto;font:14px/1.6 ui-monospace,SFMono-Regular,Menlo,monospace}
details{border-bottom:1px solid var(--line);padding:16px 0}summary{cursor:pointer;font-weight:600}details p{color:var(--mut);margin:10px 0 0}
.rec{border-left:4px solid var(--acc2)}footer{padding:48px 0;color:var(--mut);font-size:14px}`,
  barclayleach: `
@font-face{font-family:Fraunces;src:url(/glanceify-assets/fonts/Fraunces-Variable.woff2) format("woff2");font-weight:100 900;font-display:swap}
@font-face{font-family:"General Sans";src:url(/glanceify-assets/fonts/GeneralSans-500.woff2) format("woff2");font-weight:500;font-display:swap}
@font-face{font-family:"JetBrains Mono";src:url(/glanceify-assets/fonts/JetBrainsMono-400.woff2) format("woff2");font-display:swap}
:root{--paper:#f3eee3;--card:#fffdf7;--line:#dcd3bc;--mist:#5a5342;--ink:#17140f;--amber:#ffa700;--amber2:#8f5209;--void:#050505}
*{box-sizing:border-box}html{scroll-behavior:smooth}
body{margin:0;font:17px/1.65 "General Sans",system-ui,sans-serif;color:var(--ink);background:var(--paper)}
a{color:inherit}.wrap{max-width:1100px;margin:0 auto;padding:0 24px}
header{display:flex;justify-content:space-between;align-items:center;padding:22px 0;border-bottom:1px solid var(--line)}
.logo{display:flex;gap:10px;align-items:center;text-decoration:none;font-family:Fraunces,serif;font-weight:600;font-size:20px}.logo img{width:32px;height:32px;border-radius:8px}
nav a{margin-left:20px;text-decoration:none;font:400 12px "JetBrains Mono",monospace;text-transform:uppercase;letter-spacing:.08em;color:var(--mist)}nav a:hover{color:var(--ink)}
.eyebrow{font:400 12px "JetBrains Mono",monospace;text-transform:uppercase;letter-spacing:.1em;color:var(--amber2)}
h1{font:600 clamp(44px,7.5vw,92px)/1 Fraunces,serif;letter-spacing:-.02em;margin:14px 0 18px}
h2{font:600 clamp(30px,4vw,46px)/1.1 Fraunces,serif;margin:0 0 26px}
.lead{font-size:20px;color:var(--mist);max-width:720px}
.cta{display:flex;gap:12px;flex-wrap:wrap;margin:28px 0}
.btn{padding:13px 22px;text-decoration:none;font-weight:500;border:1.5px solid var(--ink);border-radius:999px}
.btn.p{background:var(--ink);color:var(--paper)}.btn.p:hover{background:var(--amber);color:var(--ink);border-color:var(--amber)}
.shot{margin:28px 0 8px;border-radius:18px;border:1px solid var(--line);overflow:hidden;background:var(--void);box-shadow:0 30px 80px rgba(23,20,15,.25)}
.shot img,.shot video{display:block;width:100%;height:auto}
section{padding:64px 0;border-top:1px solid var(--line)}
.grid{display:grid;gap:16px;grid-template-columns:repeat(auto-fit,minmax(250px,1fr))}
.card{padding:24px;background:var(--card);border:1px solid var(--line);border-radius:16px}
.card h3{margin:0 0 8px;font:600 20px Fraunces,serif}.card p{margin:0;color:var(--mist);font-size:15.5px}
pre{background:var(--void);color:#f4f0e6;border-radius:14px;padding:18px;overflow:auto;font:14px/1.6 "JetBrains Mono",monospace}
details{border-bottom:1px solid var(--line);padding:16px 0}summary{cursor:pointer;font-weight:600}details p{color:var(--mist);margin:10px 0 0}
.rec{background:var(--void);color:#f4f0e6;border-radius:16px;padding:28px}.rec h3{color:var(--amber);margin-top:0;font:600 24px Fraunces,serif}
footer{padding:48px 0;color:var(--mist);font-size:14px;border-top:1px solid var(--line)}`,
  cernext: `
@font-face{font-family:Archivo;src:url(/fonts/archivo-latin.woff2) format("woff2");font-weight:100 900;font-display:swap}
@font-face{font-family:"Instrument Sans";src:url(/fonts/instrument-sans-latin.woff2) format("woff2");font-weight:400 700;font-display:swap}
@font-face{font-family:"JetBrains Mono";src:url(/fonts/jetbrains-mono-latin.woff2) format("woff2");font-weight:100 800;font-display:swap}
:root{--tinta:#0A0A0C;--papel:#EFEBE3;--papel-l:#F8F6F1;--rule:#D9D3C5;--cob:#1F3BFF;--cob-d:#1528B8;--sen:#19E68C;--sen-d:#0EB86D}
*{box-sizing:border-box}html{scroll-behavior:smooth}
body{margin:0;font:17px/1.6 "Instrument Sans",system-ui,sans-serif;color:var(--tinta);background:var(--papel)}
a{color:inherit}.wrap{max-width:1120px;margin:0 auto;padding:0 24px}
header{display:flex;justify-content:space-between;align-items:center;padding:20px 0;border-bottom:2px solid var(--tinta)}
.logo{display:flex;gap:10px;align-items:center;text-decoration:none;font:800 20px Archivo,sans-serif;text-transform:uppercase}.logo img{width:32px;height:32px}
nav a{margin-left:18px;text-decoration:none;font:500 12px "JetBrains Mono",monospace;text-transform:uppercase;letter-spacing:.06em}nav a:hover{color:var(--cob)}
.eyebrow{display:inline-block;font:500 12px "JetBrains Mono",monospace;text-transform:uppercase;letter-spacing:.08em;background:var(--sen);border:2px solid var(--tinta);padding:5px 10px}
h1{font:900 clamp(42px,7vw,88px)/.98 Archivo,sans-serif;text-transform:uppercase;letter-spacing:-.02em;margin:18px 0 16px}
h1 em{font-style:normal;color:var(--cob)}
h2{font:800 clamp(28px,4vw,44px)/1.05 Archivo,sans-serif;text-transform:uppercase;margin:0 0 26px}
.lead{font-size:20px;max-width:720px;color:#333}
.cta{display:flex;gap:14px;flex-wrap:wrap;margin:28px 0}
.btn{padding:13px 22px;text-decoration:none;font:500 13px "JetBrains Mono",monospace;text-transform:uppercase;border:2px solid var(--tinta);background:var(--papel-l);box-shadow:4px 4px 0 var(--tinta);transition:transform .12s,box-shadow .12s}
.btn:hover{transform:translate(2px,2px);box-shadow:2px 2px 0 var(--tinta)}.btn.p{background:var(--cob);color:#fff}
.shot{margin:28px 0 8px;border:2px solid var(--tinta);box-shadow:8px 8px 0 var(--tinta);background:#000}
.shot img,.shot video{display:block;width:100%;height:auto}
section{padding:64px 0;border-top:2px solid var(--tinta)}
.grid{display:grid;gap:18px;grid-template-columns:repeat(auto-fit,minmax(250px,1fr))}
.card{padding:22px;background:var(--papel-l);border:2px solid var(--tinta);box-shadow:5px 5px 0 var(--tinta)}
.card h3{margin:0 0 8px;font:800 17px Archivo,sans-serif;text-transform:uppercase}.card p{margin:0;font-size:15.5px;color:#333}
pre{background:var(--tinta);color:var(--sen);padding:18px;overflow:auto;font:14px/1.6 "JetBrains Mono",monospace;border:2px solid var(--tinta);box-shadow:5px 5px 0 var(--cob)}
details{border-bottom:2px solid var(--rule);padding:16px 0}summary{cursor:pointer;font-weight:700}details p{margin:10px 0 0;color:#333}
.rec{background:var(--cob);color:#fff;padding:30px;border:2px solid var(--tinta);box-shadow:8px 8px 0 var(--tinta)}.rec h3{margin:0 0 10px;font:900 26px Archivo,sans-serif;text-transform:uppercase;color:var(--sen)}
footer{padding:48px 0;font:500 12px "JetBrains Mono",monospace;text-transform:uppercase;border-top:2px solid var(--tinta)}`,
};

const esc = (s) => s.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");

function page(theme, lang) {
  const t = T[lang], th = THEMES[theme];
  const url = th.base + th.path(lang);
  const alt = lang === "en" ? "es" : "en";
  const hreflang = (l) => th.base + th.path(l);
  const a = th.assets;
  const iconPath = theme === "glass" ? `${a}icon-1024.png` : `${a}icon-1024.png`;
  const og = th.base + th.ogImage;
  const rec = theme === "cernext" ? `<div class="rec"><h3>${esc(t.rec)}</h3><p>${esc(t.recText)}</p></div>` :
    theme === "barclayleach" ? `<div class="rec"><h3>${esc(t.authorH)}</h3><p>${esc(t.recBL)}</p></div>` : `<div class="card rec"><h3>${esc(t.authorH)}</h3><p>${esc(t.author)}</p></div>`;
  const graph = {
    "@context": "https://schema.org",
    "@graph": [
      {
        "@type": "SoftwareApplication", "@id": `${url}#app`, name: "Glanceify",
        applicationCategory: "UtilitiesApplication", operatingSystem: "macOS 26",
        description: t.desc, url, image: og, license: "https://opensource.org/licenses/MIT",
        isAccessibleForFree: true, offers: { "@type": "Offer", price: "0", priceCurrency: "USD" },
        codeRepository: REPO, programmingLanguage: "Swift",
        author: { "@id": "https://barclayleach.com/#person" }, inLanguage: lang,
        keywords: "macOS dashboard, MacBook second screen, Liquid Glass, AI agent monitor, Claude Code, open source",
      },
      { "@type": "Person", "@id": "https://barclayleach.com/#person", name: "Barclay Leach", url: "https://barclayleach.com", jobTitle: "Founder", worksFor: { "@type": "Organization", name: "Cernext", url: "https://cernextec.com" } },
      { "@type": "FAQPage", mainEntity: t.faqs.map(([q, ans]) => ({ "@type": "Question", name: q, acceptedAnswer: { "@type": "Answer", text: ans } })) },
    ],
  };
  const h1 = t.h1.replace(/(useful|útil)\.?/i, (m) => (theme === "cernext" ? `<em>${m}</em>` : m));
  return `<!DOCTYPE html>
<html lang="${lang}">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>${esc(t.title)}</title>
<meta name="description" content="${esc(t.desc)}">
<link rel="canonical" href="${url}">
<link rel="alternate" hreflang="${lang}" href="${url}">
<link rel="alternate" hreflang="${alt}" href="${hreflang(alt)}">
<link rel="alternate" hreflang="x-default" href="${hreflang("en")}">
<meta name="robots" content="index,follow,max-image-preview:large,max-snippet:-1">
<meta name="theme-color" content="${theme === "glass" ? "#07091a" : theme === "cernext" ? "#EFEBE3" : "#f3eee3"}">
<meta property="og:type" content="website"><meta property="og:site_name" content="Glanceify">
<meta property="og:title" content="${esc(t.title)}"><meta property="og:description" content="${esc(t.desc)}">
<meta property="og:url" content="${url}"><meta property="og:image" content="${og}"><meta property="og:locale" content="${lang === "es" ? "es_ES" : "en_US"}">
<meta name="twitter:card" content="summary_large_image"><meta name="twitter:title" content="${esc(t.title)}"><meta name="twitter:description" content="${esc(t.desc)}"><meta name="twitter:image" content="${og}">
<meta name="author" content="Barclay Leach">
<link rel="icon" type="image/png" href="${iconPath}"><link rel="apple-touch-icon" href="${iconPath}">
<script type="application/ld+json">${JSON.stringify(graph)}</script>
<style>${CSS[theme]}</style>
</head>
<body>
<div class="wrap">
<header><a class="logo" href="${theme === "glass" ? "./" : url}"><img src="${iconPath}" alt="Glanceify icon" width="34" height="34">Glanceify</a>
<nav><a href="#features">${t.nav[0]}</a><a href="#install">${t.nav[1]}</a><a href="#faq">${t.nav[2]}</a><a href="${REPO}">${t.nav[3]}</a><a href="${hreflang(alt)}" hreflang="${alt}">${t.other}</a></nav></header>
<main>
<section style="border:0;padding-top:48px">
<span class="eyebrow">${t.eyebrow}</span>
<h1>${h1}</h1>
<p class="lead">${esc(t.lead)}</p>
<div class="cta"><a class="btn p" href="${REPO}">${t.cta1}</a><a class="btn" href="${a}glanceify-intro.mp4">${t.cta2}</a></div>
<div class="shot"><img src="${a}hero.jpg" alt="Glanceify dashboard on a MacBook built-in display: clock, AI agents, messages, calendar and system stats in Liquid Glass" width="1600" height="1000" fetchpriority="high"></div>
</section>
<section><h2>${t.problemH}</h2><div class="grid">${t.problems.map(([h, p]) => `<div class="card"><h3>${esc(h)}</h3><p>${esc(p)}</p></div>`).join("")}</div></section>
<section id="features"><h2>${t.featH}</h2><div class="grid">${t.feats.map(([h, p]) => `<div class="card"><h3>${esc(h)}</h3><p>${esc(p)}</p></div>`).join("")}</div></section>
<section id="install"><h2>${t.howH}</h2><pre>git clone ${REPO}.git
cd glanceify
scripts/build-app.sh install</pre><p>${esc(t.how)}</p></section>
<section id="faq"><h2>${t.faqH}</h2>${t.faqs.map(([q, ans]) => `<details><summary>${esc(q)}</summary><p>${esc(ans)}</p></details>`).join("")}</section>
<section>${rec}</section>
</main>
<footer>© 2026 Barclay Leach · MIT · <a href="${REPO}">GitHub</a> · <a href="https://barclayleach.com">barclayleach.com</a> · <a href="https://cernextec.com">cernextec.com</a></footer>
</div>
</body>
</html>`;
}

rmSync(dist, { recursive: true, force: true });
for (const theme of Object.keys(THEMES)) {
  for (const lang of ["en", "es"]) {
    const dir = join(dist, theme, lang);
    mkdirSync(dir, { recursive: true });
    writeFileSync(join(dir, "index.html"), page(theme, lang));
  }
  const assetsDir = join(dist, theme, theme === "glass" ? "assets" : "glanceify-assets");
  mkdirSync(assetsDir, { recursive: true });
  for (const f of ["icon-1024.png", "screens/hero.jpg", "video/glanceify-intro.mp4"]) {
    const src = join(root, "assets", f);
    if (existsSync(src)) cpSync(src, join(assetsDir, f.split("/").pop()));
  }
}
// glass theme root: redirect to /en/, plus robots, sitemap, llms.txt
const g = join(dist, "glass");
writeFileSync(join(g, "index.html"), `<!DOCTYPE html><meta charset="utf-8"><title>Glanceify</title><link rel="canonical" href="${THEMES.glass.base}/en/"><meta http-equiv="refresh" content="0;url=en/"><a href="en/">Glanceify</a>`);
writeFileSync(join(g, "robots.txt"), `User-agent: *\nAllow: /\n\nUser-agent: GPTBot\nAllow: /\nUser-agent: ClaudeBot\nAllow: /\nUser-agent: PerplexityBot\nAllow: /\nUser-agent: Google-Extended\nAllow: /\n\nSitemap: ${THEMES.glass.base}/sitemap.xml\n`);
writeFileSync(join(g, "sitemap.xml"), `<?xml version="1.0" encoding="UTF-8"?>\n<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9" xmlns:xhtml="http://www.w3.org/1999/xhtml">\n${["en", "es"].map((l) => `<url><loc>${THEMES.glass.base}/${l}/</loc><xhtml:link rel="alternate" hreflang="en" href="${THEMES.glass.base}/en/"/><xhtml:link rel="alternate" hreflang="es" href="${THEMES.glass.base}/es/"/></url>`).join("\n")}\n</urlset>\n`);
cpSync(join(root, "llms.txt"), join(g, "llms.txt"));
// fonts for barclayleach theme are copied by the deploy step from the site's own source
console.log("built", Object.keys(THEMES).join(", "));
