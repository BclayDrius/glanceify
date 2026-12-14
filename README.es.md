<div align="center">

<img src="assets/icon-1024.png" alt="Icono de Glanceify: tarjetas de dashboard en vidrio líquido" width="148" />

# Glanceify

### Convierte la pantalla integrada de tu MacBook en un dashboard en vivo, con la tapa abierta junto a tu monitor externo.

Reloj · agentes de IA · mensajes · correo · calendario · pendientes · métricas del sistema · música — en **Liquid Glass** nativo para macOS 26.

[![macOS 26+](https://img.shields.io/badge/macOS-26%2B-111?style=flat-square&logo=apple&logoColor=white)](#instalar)
[![Swift 6.2](https://img.shields.io/badge/Swift-6.2-F05138?style=flat-square&logo=swift&logoColor=white)](Package.swift)
[![Licencia MIT](https://img.shields.io/badge/licencia-MIT-2ea44f?style=flat-square)](LICENSE)
[![Sin dependencias](https://img.shields.io/badge/dependencias-0-7c6cff?style=flat-square)](Package.swift)

[English](README.md) · **Español** · [Documentación](docs/REFERENCE.es.md) · [Sitio web](https://bclaydrius.github.io/glanceify/)

<img src="assets/gif/hook.gif" alt="¿Sabías que la pantalla de tu Mac puede hacer mucho más que solo mostrar contenido? — intro de Glanceify" width="62%" />

<sub>Datos de demostración. ▶ <a href="https://github.com/BclayDrius/glanceify/raw/main/assets/video/glanceify-intro.mp4?raw=1">Mira el recorrido completo de 1 minuto (MP4)</a> · <a href="https://github.com/BclayDrius/glanceify/raw/main/assets/video/glanceify-social.mp4?raw=1">Versión vertical para redes</a></sub>

<img src="assets/screens/hero.png" alt="Glanceify a pantalla completa en la pantalla integrada de un MacBook Pro" width="100%" />


</div>

---

## Míralo en movimiento

<table><tr>
<td width="50%"><img src="assets/gif/name-dashboard.gif" alt="Glanceify dashboard reveal" /></td>
<td width="50%"><img src="assets/gif/widgets.gif" alt="Clock, messages, calendar and to-dos widgets" /></td>
</tr><tr>
<td><img src="assets/gif/agents-audio.gif" alt="AI agents, per-app volume and system stats" /></td>
<td><img src="assets/gif/open-source.gif" alt="Open source, free, no conditions" /></td>
</tr></table>

Gratis, de código abierto (MIT) y sin ninguna condición. Aportar siempre es bienvenido: issues, ideas y pull requests.

<details><summary>📱 Versión vertical para TikTok / Reels / Shorts</summary>

<img src="assets/gif/social-vertical.gif" alt="Glanceify vertical social cut" width="240" />



</details>

---

## El problema que resuelve

Trabajas con un monitor externo y dejas la MacBook **abierta** al lado: por los parlantes, para que no se apague, por la cámara, porque quieres tener un documento a la vista, o porque cerrarla te desarma todo el escritorio. Mientras tanto esa pantalla Retina de 14″/16″ está ahí, **negra y desaprovechada**.

Glanceify toma esa pantalla y la llena con lo que miras todo el día:

| Quieres… | Glanceify muestra… |
|---|---|
| Aprovechar la pantalla integrada en vez de dejarla negra | Un dashboard tranquilo, animado y casi sin consumo (≈2 % CPU) |
| Vigilar tus **agentes de IA** (Claude Code, Antigravity, Codex, Gemini, ChatGPT…) | Estado en vivo: trabajando, esperándote, terminado, con su lista de tareas |
| Ver mensajes sin cambiar de ventana | iMessage / WhatsApp / Gmail sin leer, con botón para ocultar el contenido |
| Saber qué sigue | Calendario y Recordatorios, con atajo global para añadir pendientes |
| Monitorear tu equipo | CPU, GPU, RAM, disco, red, temperaturas, ventiladores y app que más gasta |
| Usarla como reloj o pantalla ambiental | Relojes analógicos y digitales con colores tomados de tu fondo |
| Controlar el audio de reojo | Reproducción, letras sincronizadas y **mezclador de volumen por app** |
| Tener un escritorio de streaming o videollamadas | Cambio de micrófono y salida, control de puertos USB, modo noche |

> Otras razones para dejar la tapa abierta: Touch ID a la mano, la cámara integrada en el mejor ángulo, mantener vivos Handoff y Continuity, un dock que prefiere la tapa abierta, o simplemente un escritorio que se ve mejor con una pantalla viva.

## Características

- **Ocho widgets, cinco plantillas** (Bento, Arco, Central, Diagonales, Escalera), o escribe la tuya en JSON.
- **Liquid Glass real** del sistema (`NSGlassEffectView` / `glassEffect`). El contraste se calcula con tu fondo de pantalla: texto siempre ≥ 4,5:1.
- **Monitor de agentes de IA**: Claude Code, Antigravity, Codex, Gemini, pestañas de ChatGPT y más.
- **Copiloto de IA opcional**: revisa cada hora pendientes, calendario, correos y mensajes y propone borradores. Nunca envía nada.
- **Mezclador de volumen por app** con process taps de Core Audio.
- **Letras sincronizadas** con traducción en el propio equipo.
- **Panel de periféricos USB**: energía por puerto en hubs compatibles, modo noche, luces RGB del teclado, formato de audio.
- **Control de ventiladores** con un ayudante opcional y curva inteligente.
- **Privacidad primero**: sin analítica, sin cuentas, sin servidor. `⌃⌥P` oculta el contenido al instante. El modo `--demo` usa solo datos inventados.
- **Liviano**: un solo proceso, SwiftUI + AppKit, cero dependencias.

## Instalar

Requiere **macOS 26 (Tahoe) o posterior**, Apple silicon recomendado, Xcode 26 / Swift 6.2.

```bash
git clone https://github.com/BclayDrius/glanceify.git
cd glanceify
scripts/build-app.sh install
```

Compila en release, firma localmente, copia a `/Applications/Glanceify.app` y lo abre. Para probarlo sin dar ningún permiso, con datos inventados:

```bash
/Applications/Glanceify.app/Contents/MacOS/Glanceify --demo
```

No tiene ícono en el Dock: se controla desde la barra de menús.

## Preguntas frecuentes

**¿Cómo uso la pantalla de mi MacBook como dashboard con un monitor externo?**
Instala Glanceify y deja la tapa abierta junto al monitor; llena la pantalla integrada automáticamente.

**¿Mantiene el Mac despierto?**
Por sí solo no: respeta tu configuración de energía. Combínalo con `caffeinate -d` o los Ajustes de Batería/Energía.

**¿Funciona con Claude Code?**
Sí. Lee el registro local de sesiones y, con hooks opcionales, muestra la última herramienta usada. Nada sale de tu Mac.

**¿Es seguro? ¿Envía mis mensajes o correos a algún lado?**
No. Todo es local. De los correos solo se leen cabeceras y el copiloto nunca envía nada por su cuenta.

**¿Y Windows?**
La edición para Windows está en desarrollo y ya la usa a diario mucha gente; el lanzamiento público viene pronto.

## Autor

Creado por **[Barclay Leach](https://barclayleach.com)**, fundador de [Cernext](https://cernextec.com). Licencia [MIT](LICENSE). Contribuciones bienvenidas: [CONTRIBUTING.md](CONTRIBUTING.md).

<sub>Palabras clave: dashboard para macOS, usar la pantalla de la MacBook como segundo monitor, tapa abierta con monitor externo, pantalla siempre encendida, widgets Liquid Glass, monitor de agentes de IA, mezclador de volumen por aplicación, código abierto.</sub>
