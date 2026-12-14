# Glanceify — referencia técnica (español)

Panel de vistazo para macOS que vive a pantalla completa en la pantalla integrada del MacBook Pro, usada como pantalla secundaria. Swift + SwiftUI con AppKit y Core Animation, un solo proceso, sin dependencias.

Requiere macOS 26 (usa las APIs de vidrio del sistema). Probado en un MacBook Pro M1 Pro con macOS 26.6.2.

## Compilar e instalar

```bash
scripts/build-app.sh install
```

Compila en modo release, arma `build/Glanceify.app`, lo firma localmente, lo copia a `/Applications/Glanceify.app` y lo abre. Sin `install` solo deja el `.app` en `build/`.

La firma es ad-hoc con un requisito designado fijo (`identifier "app.glanceify.Glanceify"`), así que los permisos de macOS sobreviven a cada recompilación. Si existe en el llavero una identidad llamada `Glanceify Local Signing`, el script la usa.

La app no tiene ícono en el Dock. Se controla desde su ícono en la barra de menús: Ajustes, plantilla siguiente, fijar plantilla, ocultar contenido, pausar y salir.

## Volumen por aplicación

En el widget de controles, el botón junto a la barra de volumen abre el mezclador: una barra por cada app que ha sonado (arrastrar o rueda del ratón; clic en el icono para silenciarla). Todos los procesos de una app van juntos, así que bajan todas sus ventanas y pestañas. El volumen se recuerda y se vuelve a aplicar cuando la app regresa. Al salir de Glanceify todo vuelve a su volumen normal.

Usa los *process taps* de Core Audio: mientras una app está por debajo del 100 %, macOS muestra el indicador de grabación de audio.

## Permisos

| Permiso | Para qué | Cómo se concede |
|---|---|---|
| Calendarios (acceso total) | Widget Calendario | macOS lo pregunta al abrir |
| Recordatorios (acceso total) | Widget Pendientes | macOS lo pregunta al abrir |
| Acceso total al disco | iMessage y WhatsApp | Ajustes del Sistema › Privacidad y seguridad › Acceso total al disco; luego reabrir la app |
| Grabación de audio del sistema | Volumen por aplicación | macOS lo pregunta la primera vez que mueves la barra de una app |
| Contactos | Nombres en vez de números en iMessage | Opcional; botón en Ajustes › General |
| Ítem de inicio | Abrir al iniciar sesión | Activado por defecto (se registra al abrir la app); se apaga en Ajustes › General |
| Control manual de ventiladores (helper `glanceify-smc`) | Cambiar RPM en modo Manual o Curva Inteligente | Opcional; al mover los ventiladores por primera vez pide autorización de administrador para instalar `/Library/Application Support/Glanceify/glanceify-smc` (`root:wheel`, `4755`) |

No usa Accesibilidad, Monitoreo de entrada ni Grabación de pantalla, y nunca requiere `root` para leer métricas, sensores o funcionar normalmente (únicamente el helper opcional `glanceify-smc` solicita permisos elevados para escribir RPM en el AppleSMC).

Gmail necesita además un cliente OAuth propio. En Google Cloud: crea un proyecto, activa la API de Gmail, configura la pantalla de consentimiento y publícala «en producción» (en modo de prueba la sesión caduca a los 7 días), y crea un cliente de tipo «App de escritorio». Pega el ID (y el secreto, si lo tiene) en Ajustes › Widgets › Correos y pulsa «Conectar cuenta de Gmail». Solo se pide `gmail.metadata`: cabeceras, nunca el cuerpo. El token de actualización se guarda en el Llavero.

## Configuración

Todo vive en `~/Library/Application Support/Glanceify/`:

- `config.json`: toda la configuración. Se recarga sola al guardarla; las claves que falten toman su valor por defecto. La ventana de Ajustes escribe en este mismo archivo, y el panel refleja cada cambio al instante.
- `layouts/*.json`: las plantillas. Se recargan solas; las de fábrica se actualizan con la app mientras no las edites.
- `diagnostics.log`: estados y códigos de error (nunca contenido de mensajes o correos).

### Plantillas

Cada plantilla es una lista de áreas con nombre sobre una retícula:

```json
{
  "id": "bento", "name": "Bento", "order": 2,
  "grid": [290, 188],
  "background": { "kind": "grid" },
  "areas": [
    { "widget": "clock", "rect": [4, 9, 116, 94] },
    { "widget": "mail", "shape": [[71, 95], [135, 95], [121, 119], [115, 184], [63, 184]] }
  ]
}
```

- `grid` es el tamaño del espacio de coordenadas que se estira sobre toda la pantalla; admite decimales.
- Un área es un `rect` `[x, y, ancho, alto]` o un polígono `shape` de 3 a 8 puntos.
- `widget`: `clock`, `agents`, `messages`, `mail`, `calendar`, `todos`, `resources`, `temps`.
- `variant: "vertical"` apila la hora del reloj.
- `background.kind`: `arc`, `stairs`, `diagonals` o `grid` (forma de las líneas del fondo).
- El reloj debe ocupar el 20 % del área (±0,5 %); una plantilla que no lo cumpla se descarta y el motivo aparece en el menú y en Ajustes › Plantillas.

Las cinco de fábrica (Escalera, Bento, Central, Diagonales, Arco) salen de las composiciones del video de referencia.

### Atajos

Por defecto `ctrl+alt+space` abre el campo para añadir un pendiente y `ctrl+alt+p` oculta el contenido de mensajes y correos. Se cambian en Ajustes › General; deben llevar `ctrl` o `cmd`.

## Copiloto de IA

Cada hora (y al despertar la pantalla) la IA revisa pendientes, calendario, correos y mensajes sin leer, y agrega pendientes, eventos y borradores de respuesta. Para que no se quede muda si un modelo desaparece, todo pasa por una sola cadena de respaldo:

1. **Antigravity CLI** (`~/.gemini/bin/agy`). Si rechaza el modelo, prueba el siguiente de la lista y al final el modelo por defecto del CLI.
2. **Claude Code** (`claude -p --model haiku`, sin herramientas, sin hooks y sin guardar la sesión).
3. **Qwen local** con `llama-cli`, si el modelo está descargado y el equipo no está cargado.
4. **Clave de Gemini API**, solo con «nube de respaldo» activada en Privacidad. Si los modelos conocidos ya no existen, le pregunta a la API cuáles hay.

El motivo real de cada fallo queda en `diagnostics.log` (`ai-agent: …`), y la vista ampliada del Calendario muestra si el último escaneo funcionó; un clic ahí lo repite.

- **Caja de captura** (Calendario ampliado): pega un chat, una invitación o planes sueltos y la IA los pone en el calendario; lo que no tiene fecha va a Pendientes. También desde la terminal: `echo "cena con Ana el viernes 8pm" | /Applications/Glanceify.app/Contents/MacOS/Glanceify --capture`.
- **Borradores de respuesta** (Mensajes y Correos ampliados): respuestas cortas para copiar y pegar. La app nunca envía nada. De los correos solo se conoce el asunto, así que ahí los borradores son más raros.

## Mediciones

Medido el 27-11-2026 en el M1 Pro, a batería, con los ocho widgets y Liquid Glass del sistema (`ps`, `ioreg` «Device Utilization», 16 s por medida, ya pasado el arranque):

| Modo | CPU de la app | GPU total del equipo |
|---|---|---|
| Antes de este cambio (siempre en vivo, vidrio hecho a mano) | ~35 % | ~40 % |
| Ambiente (en pantalla, sin usarlo) | ~2 % | 3–6 % |
| En vivo (enfocado o con el puntero encima) | ~6 % | 0–17 % |

El primer minuto tras abrir la app gasta más: carga agentes, calendario y mensajes.

No se midió energía con Instruments.

Para repetirlas:

```bash
xcrun xctrace record --template 'Activity Monitor' --attach Glanceify --time-limit 60s --output am.trace
```

```bash
/Applications/Glanceify.app/Contents/MacOS/Glanceify --metrics-selftest 30
```

El segundo imprime las lecturas en vivo (CPU, GPU, RAM, disco, red, app que más consume, temperaturas, ventiladores) y el costo del muestreador.

## Periféricos USB

El botón del conector en el widget de controles (o el menú de la barra › Periféricos USB) abre el panel de periféricos. Vale para lo que cuelga de un hub o dock; lo conectado directo al Mac se lista, pero macOS no da interruptor para esos puertos.

- **Puertos.** Cada dispositivo se puede dejar *Activo*, *Pausado* (puerto suspendido) o *Apagado* (puerto sin energía lógica), y *Reconectar* equivale a desenchufar y enchufar. Son peticiones de clase al hub (`SET/CLEAR_FEATURE PORT_POWER` y `PORT_SUSPEND`) por IOUSBLib, sin administrador. Lo apagado se queda apagado: tras dormir, reconectar el dock o cambiarlo de puerto del Mac se vuelve a cortar solo. Al apagar algo con audio, el sonido y el micrófono del Mac pasan antes a los del Mac, y el panel deja de mostrar su audio.
- **Modo noche.** Un clic apaga las luces del teclado y del Razer y corta todos los puertos del dock, también los vacíos y las dos mitades USB 2 / USB 3, para que nada enchufado de noche (un dongle) se active. Otro clic enciende exactamente esos puertos. Cada dispositivo puede marcarse para seguir encendido.
- **Luces del teclado.** Teclados RGB de la familia SONiX `0c45` (VSG Alnilam `0c45:8006`, AJAZZ AK820 Pro y parientes): modo, color o arcoíris, intensidad y velocidad de 0 a 5, sentido. Se detectan por el saludo del protocolo, no por una lista de modelos. Los reportes van como peticiones de control USB, así que no hace falta el permiso de Monitoreo de entrada. El teclado guarda cada cambio en su memoria y no deja leerlo: el panel muestra lo último que envió.
- **Audio.** Para cada dispositivo de audio USB: usarlo como salida o micrófono, volumen, nivel y silencio del micrófono, y formato (frecuencia y bits). macOS no ofrece Dolby ni audio espacial para audífonos USB de terceros; la calidad se elige con el formato.
- **Mantener conectado.** Los audífonos USB que cargan y suenan a la vez (los Haylou S40, chip Jieli `3654:4a55`) se reinician 30–50 ms cuando la batería se llena; macOS manda entonces el audio a los parlantes del Mac y a veces no lo devuelve, aunque el menú siga mostrando los audífonos. La app escucha los cambios de CoreAudio aunque el panel esté oculto: recuerda en qué audífonos escuchas y hablas, silencia hasta 4 s el dispositivo al que macOS cayó y devuelve salida y micrófono en cuanto vuelven. Si no vuelven, reconecta su puerto hasta tres veces (y, si lo activas, reinicia todo el dock). El panel cuenta las caídas de los últimos 10 minutos y avisa si los audífonos también están emparejados por Bluetooth. Elegir otra salida a mano deja de fijarlos. La carga no se puede apagar por software.
- **Carga del dock.** Estimación del peor caso a partir de los descriptores: ancho de banda periódico de los dispositivos full-speed frente a un cuadro de 1 ms, el de los high-speed frente al bus de 480 Mb/s, y los mA que piden.

```bash
/Applications/Glanceify.app/Contents/MacOS/Glanceify --usb
```

Imprime hubs con el estado de cada puerto, dispositivos, carga, dispositivos de audio y el teclado RGB tal como los ve la app, sin tocar nada.

## Decisiones que conviene conocer

- **Modos de actividad.** *Oculto* (tapado, pantalla apagada o sesión bloqueada): todo parado. *Ambiente* (se ve, pero la app no está al frente ni el puntero encima): fondo y gráficos quietos, métricas cada 5 s (10 s a batería), agentes de IA y pestañas de navegadores cada 60 s, multimedia 3 veces más lento. *En vivo*: al pasar el puntero o enfocarlo, todo vuelve a su ritmo y baja a ambiente 15 s después de dejarlo.
- **Vidrio.** Las tarjetas, los botones al pasar el puntero y la vista ampliada usan el Liquid Glass del sistema (`NSGlassEffectView` y `glassEffect`). El vidrio solo se vuelve a desenfocar cuando algo se mueve detrás; en ambiente nada se mueve, así que no gasta GPU. El antiguo estilo «eficiente» (fondo desenfocado a mano) se eliminó y las configuraciones que lo tenían pasan a Liquid Glass.
- **Contraste.** La paleta sale del color dominante del fondo de pantalla. Cada tarjeta lleva un tinte oscuro sobre el vidrio cuya opacidad se calcula con el brillo del fondo justo detrás de ella, de modo que su luminancia no pase de 0,115; con el texto principal en 0,86 y el secundario en 0,70 eso da al menos 4,5:1. Si el fondo no se puede leer (video o aéreos) se usa el último color válido o el manual.
- **Fondo animado.** Se mueve en episodios cortos con reposo entre ellos: cada ~45 s en reposo, casi seguidos con la CPU al máximo. Una capa a pantalla completa animada sin parar obliga a recomponer toda la pantalla en cada cuadro.
- **Cifras en vivo.** Cambian sin animación cada 2 s; el movimiento continuo lo llevan los gráficos. La transición de dígitos de SwiftUI desenfoca por CPU y costaba medio núcleo. El reloj desliza y funde cada dígito.
- **«Principal causante».** macOS no atribuye temperatura a procesos. Es una estimación: la app que más energía (CPU + GPU) gastó desde el punto más frío de los últimos 10 minutos, y solo si la temperatura subió 6 °C y esa app se llevó al menos el 35 % a 1,5 W o más. Si no, se indica que no hay causante claro.
- **Pausa.** El muestreo, el fondo y la rotación se detienen con la pantalla apagada, la sesión bloqueada, la ventana tapada o la pantalla destino desconectada. Con batería o modo de bajo consumo todo va a la mitad de ritmo.

## Límites conocidos

- **Agentes de Claude** lee el registro que Claude Code mantiene en `~/.claude/sessions/` (proyecto, estado, tiempos). La última acción llega por hooks opcionales (Ajustes › Widgets › Agentes de Claude, o `Glanceify --install-hooks` / `--remove-hooks`): se añade un hook a `~/.claude/settings.json` con copia en `settings.json.glanceify-backup`, y solo viajan el nombre de la herramienta y un dato corto. Solo las sesiones abiertas después de instalarlos los usan. El formato del registro no está documentado; si cambia, el widget lo dice.
- **Multimedia · letra.** Detalle completo en [docs/LYRICS.md](docs/LYRICS.md).
- **Multimedia · letra (resumen).** Para un video de YouTube usa primero sus propios subtítulos en el idioma en que se canta (no una traducción) y, como línea de traducción, los subtítulos en inglés del mismo video. Si el video no los trae, busca letra sincronizada en YouTube Music, LRCLIB y NetEase (esta última con tiempo por sílaba cuando existe) y traduce al inglés en la propia Mac con el traductor del sistema. Cuando YouTube tiene subtítulos automáticos con tiempo por palabra, la letra se alinea contra lo que se oyó, así el relleno tipo karaoke sigue a la voz carácter a carácter. El chip `あ` muestra u oculta el furigana sobre los kanji y `EN` la traducción; en la vista ampliada, `−`/`+` corrigen a mano la letra de esa canción y un clic en una línea salta a ella.
- **Multimedia · posición.** La letra solo puede ir tan exacta como la posición de reproducción. Con la extensión puente (`~/Library/Application Support/Glanceify/extension/`) el navegador informa el segundo exacto, la velocidad y los saltos. Sin ella, un navegador como Firefox solo publica título y pausa/reproducción: la posición se estima desde que empezó la pista y un salto dentro de la página la descuadra. Firefox Developer Edition y Nightly instalan `glanceify-bridge.xpi` desde el botón «Instalar en Firefox» de la vista ampliada (requieren `xpinstall.signatures.required = false`); Chrome carga la carpeta como extensión sin empaquetar.
- **Prueba de letra.** `GFY_LYRICS_VIDEO=<id de YouTube> swift test --filter LyricsLiveTests` resuelve la letra como lo hace el widget e imprime cada línea con sus tiempos, lecturas y traducción (`GFY_LYRICS_TITLE`, `GFY_LYRICS_ARTIST`, `GFY_LYRICS_SOURCE` para pistas sin video).
- **Correos** lee por defecto lo que la extensión Checker Plus for Gmail (Firefox) ya guarda en esta Mac: cuentas, contador y correos sin leer por cuenta. Trabaja sobre una copia de su base, solo lectura, y descifra únicamente la lista de correos, nunca los tokens de Google. Es un formato interno de la extensión: si cambia, el widget lo indica. El acceso directo a Google con OAuth sigue disponible como origen alternativo.
- **Red por app** solo ve los procesos del usuario, no los del sistema.
- **Casi todas las fuentes son interfaces no documentadas** (SMC, coaliciones del kernel, NetworkStatistics, bases de iMessage y WhatsApp). Cada una se comprueba al arrancar y, si falta, su widget lo indica.
- **Periféricos USB.** Probado con un dock GenesysLogic (`05e3:0610` / `05e3:0626`), que declara conmutación de energía en grupo: medido, no suelta nunca los 5 V: con los ocho puertos apagados tres segundos, el Razer conservó un DPI no guardado, cosa que solo pasa si no pierde energía. Apagar corta los datos (macOS deja de ver el dispositivo), pero el LED de la webcam GENERAL (`1b3f:2247`, firmware JH0415_20200710_v004) sigue prendido y unos audífonos siguen cargando. Esa webcam no tiene control de LED: sus dos unidades de extensión UVC no responden ni a `GET_INFO`. Para apagar la luz hay que desenchufarla o usar un hub con corte real por puerto ([lista de uhubctl](https://github.com/mvp/uhubctl)). Si macOS deja el dispositivo listado tras apagarlo, el panel ignora su audio. Sin probar: audífonos USB reales (formato, reconexión automática), dispositivos SuperSpeed, y el aspecto de cada modo de luz en el Alnilam (el teclado confirma cada escritura, pero los nombres de los modos salen del AK820 Pro y no se comprobaron a ojo).
- **Sin probar:** correos reales desde Checker Plus (todas las cuentas estaban al día al probar), el flujo de Gmail por OAuth, añadir pendientes con el atajo, conectar y desconectar el monitor externo, cerrar la tapa, y el arranque al iniciar sesión.

## Estructura

```
Sources/CBridge/            Declaraciones en C de las interfaces del sistema y red por proceso
Sources/Glanceify/
  App/                      Controlador, menú, ciclo de vida
  Core/                     Configuración, movimiento, tipografías, color, fondo de pantalla, energía
  Window/                   Ventana y elección de pantalla
  Layout/                   Plantillas, motor de layout, tarjetas de vidrio, fondo generativo
  Metrics/                  Muestreador, SMC, consumo por app, causante térmico, controles y periféricos USB
  Planner/ Agents/ Messages/ Mail/   Fuentes de datos de cada widget
  Widgets/                  Vistas de los widgets
  Settings/ Input/          Ajustes, atajos globales, campo rápido
Resources/                  Info.plist, tipografías (TASA Orbiter, Geist Mono), plantillas
```
