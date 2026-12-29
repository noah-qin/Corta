# Guía de uso

[Índice de la documentación (inglés)](../../README.md) · [Presentación del proyecto](README.md)

🇺🇸 [English](../../USER-GUIDE.md) · 🇨🇳 [简体中文](../zh-CN/USER-GUIDE.md) · 🇭🇰 [繁體中文](../zh-Hant/USER-GUIDE.md) · 🇯🇵 [日本語](../ja/USER-GUIDE.md) · 🇰🇷 [한국어](../ko/USER-GUIDE.md) · 🇩🇪 [Deutsch](../de/USER-GUIDE.md) · 🇫🇷 [Français](../fr/USER-GUIDE.md) · 🇪🇸 [Español](USER-GUIDE.md) · 🇧🇷 [Português](../pt-BR/USER-GUIDE.md)

> Esta página es una traducción de [USER-GUIDE.md](../../USER-GUIDE.md), tal como estaba en el commit
> [`68169b9`](https://github.com/noah-qin/Corta/blob/68169b98164d5780f2959377a810eaf1be55e524/docs/USER-GUIDE.md).
> Si la versión en inglés ha cambiado desde entonces, o si ambas difieren, prevalece la versión en inglés.
> Los nombres de la interfaz siguen la interfaz en español de Corta; las claves de configuración, los comandos y el código se mantienen en el original.
> Los cambios de pegado, enlaces y trabajo remoto se han actualizado según este commit inglés: [`6e5f7d5`](https://github.com/noah-qin/Corta/blob/6e5f7d5/docs/USER-GUIDE.md).
> [Espacios de trabajo · English](../../USER-GUIDE.md#workspaces)
> Las indicaciones sobre la conexión SFTP, el uso compartido, la reanudación de transferencias y la recuperación de la disposición anterior de las ventanas siguen la versión en inglés `1ed577c6`.
> Idioma de la app · [English `17080fe7`](https://github.com/noah-qin/Corta/blob/17080fe79d85305012bd485831c950ef475c54a0/docs/USER-GUIDE.md#language)
> V2 · [English `1a04fd08`](https://github.com/noah-qin/Corta/blob/1a04fd08358ca0f4c9b386a30958766b843e99c0/docs/USER-GUIDE.md)

Todo lo que hace Corta y cómo llegar a ello. Cada sección dice dónde está la función — un menú, un atajo, un ajuste — y
enlaza con la referencia que tiene los detalles. Los atajos son los predeterminados, y todos salvo Buscar siguiente y
Buscar anterior se pueden cambiar ([Atajos de teclado](#keyboard-shortcuts)).

- [Instalar y actualizar](#install-and-update)
- [Si vienes de otro terminal](#coming-from-another-terminal)
- [Ventanas, pestañas y paneles](#windows-tabs-and-panes)
  - [Salto rápido y árboles de trabajo de Git](#quick-jump-and-git-worktrees)
- [Espacios de trabajo](#workspaces)
- [Simuladores móviles](#mobile-simulators)
- [Texto, fuentes y temas](#text-fonts-and-themes)
- [Sesiones privadas y uso compartido](#private-sessions-and-sharing)
- [Personalizar el terminal](#personalizing-the-terminal)
- [Cuando termina una sesión](#when-a-session-ends)
- [Historial, búsqueda y selección](#scrollback-search-and-selection)
  - [Inspeccionar un fallo](#inspect-a-failed-command)
  - [Modo de copia con teclado](#keyboard-copy-mode)
  - [Reutilizar un argumento reciente](#reuse-a-recent-argument)
- [Enlaces y referencias a archivos](#links-and-file-references)
- [Integración del shell](#shell-integration)
- [El directorio de trabajo](#the-working-directory)
- [Sugerencias de carpetas (zsh)](#directory-suggestions-zsh)
- [Sugerencias del historial (zsh)](#history-suggestions-zsh)
- [Trabajo remoto: SSH y SFTP](#remote-work-ssh-and-sftp)
  - [Marcar servidores de producción y preproducción](#mark-a-production-or-staging-server)
- [Imágenes en el terminal](#images-in-the-terminal)
- [Crear un dispositivo y buscar apps](#simulators)
- [La paleta de comandos](#the-command-palette)
- [Integración con macOS](#macos-integration)
- [Velocidad y batería](#speed-and-battery)
- [Ajustes y archivo de configuración](#settings-and-the-config-file)
- [Atajos de teclado](#keyboard-shortcuts)
- [Cuando algo va mal](#when-something-goes-wrong)
- [Estado de los agentes de código y notificaciones de programas](#coding-agent-state-and-program-notifications)
- [Programas que usan extensiones OSC](#programs-using-osc-extensions)

<a id="install-and-update"></a>

## Instalar y actualizar

Antes de probar la V2, cierra Corta y guarda copias de `~/.config/corta/config` y `~/Library/Application Support/Corta/`, incluidos los cambios sin subir. Los atajos personalizados tienen prioridad sobre los nuevos valores por omisión. Se conserva el valor `copy-on-select-local-only = false` guardado.

Para [recuperar la disposición de ventanas de v1.9.2](#restore-a-v192-layout), conserva ambos archivos antes de desinstalar Corta.

Corta necesita **macOS 26.0 o posterior**, **Apple silicon** y una **GPU compatible con Metal 4**. Una máquina virtual con
GPU paravirtualizada no puede dibujar el terminal. Descarga el `.dmg` y su archivo `.sha256` desde
[GitHub Releases](https://github.com/noah-qin/Corta/releases/latest), guarda ambos en la misma carpeta y comprueba allí
la suma de verificación antes de abrir la imagen (sustituye `x.y.z` por la versión descargada):

```sh
shasum -a 256 -c Corta-x.y.z.dmg.sha256
open Corta-x.y.z.dmg
```

Arrastra Corta a Aplicaciones y después expulsa la imagen. Las versiones desde la 1.1.9 son imágenes de disco; la 1.1.8 y
anteriores conservan sus ZIP originales.

Las versiones oficiales están firmadas con Developer ID y notarizadas. Si macOS rechaza una descarga, sigue la
[Solución de problemas](TROUBLESHOOTING.md#installing). Si se abre desde cualquier otro lugar, Corta ofrece moverse a
`/Applications` (`suggest-applications-folder`).

**Actualizaciones.** **Corta ▸ Buscar actualizaciones…** comprueba al momento; una comprobación en segundo plano se
ejecuta una vez al día salvo que `update-auto-check = false`. Una actualización solo se instala cuando tú lo decides.

<a id="coming-from-another-terminal"></a>

## Si vienes de otro terminal

En **Ajustes ▸ General ▸ Archivo de configuración**, elige un perfil, una paleta o un archivo de preferencias
de iTerm2, o una configuración de Ghostty. Revisa los cambios, los conflictos y los elementos omitidos.
Tras tu confirmación, Corta escribe solo los ajustes compatibles en `~/.config/corta/config`. Nunca ejecuta
comandos del archivo de origen. Para deshacer la última importación, abre la paleta de comandos (⇧⌘P)
antes de editar la configuración o salir de Corta.

**Corta ▸ Importar ajustes del terminal…** también abre archivos de hasta 1 MiB. Si hay varios perfiles de iTerm2, elige uno. Corta omite inclusiones y variables de entorno. **Corta ▸ Deshacer importación de ajustes del terminal** recupera la única copia de seguridad que se guarda en memoria.

También puedes editar el archivo directamente. La tabla indica la clave de Corta para cada función habitual.
Consulta [Configuration](../../CONFIGURATION.md) (en inglés) para ver los valores y cuándo se aplican.

| Si dependías de… | En Corta |
| :--- | :--- |
| ⌥ como Meta / Alt (*Left Option key: Esc+* de iTerm2, `macos-option-as-alt` de Ghostty) | `option-as-meta = true`. Desactivado por defecto, para que ⌥ escriba `é`, `ø` y `–` como hace macOS. |
| Copiar al seleccionar | `copy-on-select = true` · [`copy-on-select-local-only = true`](#private-sessions-and-sharing) |
| Programas que copian al portapapeles a través de `ssh` o desde `tmux` (OSC 52) | `allow-clipboard-write = true`. Desactivado por defecto; leer el portapapeles no es posible con ningún ajuste. |
| Que pregunte antes de cerrar una ventana ocupada | `confirm-close`, activado por defecto. |
| Ventanas que se reabren donde las dejaste | `restore-windows`, activado por defecto. Vuelven las disposiciones, las pestañas y los directorios de trabajo; los procesos y el texto del terminal, no. |
| Tu propio esquema de colores | Un tema definido en el archivo (`theme.<name>.*`), o **Visualización ▸ Editor de temas…**. [Crear y editar temas](#creating-and-editing-themes). |
| Tus propios atajos | `bind.<command> = <shortcut>`. Los nombres de los comandos están en [Atajos de teclado](#keyboard-shortcuts). |
| Una fuente a tu elección | **Ajustes ▸ Apariencia ▸ Fuente**, o `font-family`. Solo se ofrecen familias monoespaciadas que Corta puede colocar en su cuadrícula. |
| Ligaduras, transparencia o ajustes por perfil | No disponibles; [no se incluyen](../../CONFIGURATION.md#6-what-is-deliberately-not-configurable), y cada uno requiere antes una decisión. Los preajustes cubren un shell, un directorio y un entorno ([Presets](../../CONFIGURATION.md#4a-presets)). |
| El modo de control `tmux -CC` | No compatible (D09). Un `tmux` normal se ejecuta dentro de Corta como cualquier programa. |

**Integración del shell.** Las sesiones locales estándar de zsh cargan los hooks de Corta sin tocar tus archivos de inicio.
Si tu `~/.zshrc`, `~/.bashrc` o `config.fish` todavía carga la integración de otro terminal — la de iTerm2, WezTerm o
Visual Studio Code —, **Ajustes ▸ Terminal ▸ Integración del shell** avisa de que puede haber un conflicto; ambas pueden
emitir marcas de prompt. Consulta [Integración del shell](#shell-integration).

**`TERM`.** Corta se anuncia como `xterm-256color` (D08). Un host remoto que ya funciona con iTerm2 o Terminal.app no
necesita nada nuevo; uno configurado para `xterm-ghostty` o `xterm-kitty` recibe en su lugar el valor habitual.

Los comportamientos que difieren en cosas más pequeñas — copiar, cerrar, las insignias
remotas — están reunidos en
[Solución de problemas → Comportamientos distintos de otros terminales](TROUBLESHOOTING.md#behaviour-that-differs-from-other-terminals).

<a id="windows-tabs-and-panes"></a>

## Ventanas, pestañas y paneles

Las pestañas están en la fila de la barra de título, junto a los botones de cerrar, minimizar y zoom de la ventana. Cada una
muestra el programa que ejecuta su panel activo — un mosaico oscuro de prompt para un shell, los colores propios del programa
en otro caso — y luego su nombre y directorio, alineados a la izquierda. Un programa muestra su icono solo cuando toma el
terminal — una REPL, un editor, un agente, un `ssh` conectado —; un comando que solo se ejecuta e imprime, como
`java -version` o `git status`, conserva el mosaico del prompt. Una pestaña con paneles divididos apila los iconos de
los demás paneles detrás del de delante, algo girados; al hacer clic en un panel, su programa pasa al frente. Pasa el puntero
por una pestaña para ver su botón de cerrar, arrástrala para reordenarla, haz doble clic para renombrarla y clic derecho para
Nueva pestaña, Renombrar pestaña…, Cerrar pestaña y Cerrar las demás pestañas. Cuando hay más pestañas de las que caben, la
fila se desplaza de lado — desliza sobre ella o gira la rueda del ratón encima — y sigue a la pestaña que seleccionas.

![Pestañas en la fila de la barra de título con sus iconos de programa](../../brand/native-tab-icon.png)

| Para… | Usa |
| --- | --- |
| Abrir una ventana / una pestaña | ⌘N / ⌘T |
| Nueva ventana privada | ⇧⌘N |
| Salto rápido… | ⇧⌘J |
| Pestaña anterior / siguiente | ⇧⌘[ / ⇧⌘], o ⇧⌃Tab / ⌃Tab |
| Mostrar la pestaña 1–8 / la última | ⌘1–⌘8 / ⌘9 |
| Renombrar la pestaña actual | Doble clic en el título de la pestaña, o clic derecho ▸ Renombrar pestaña… |
| Dividir el panel a la derecha / hacia abajo | ⌘D / ⇧⌘D |
| Mover el foco entre paneles | ⌥⌘ + tecla de flecha |
| Redimensionar el panel activo | ⌃⌘ + tecla de flecha |
| Llenar la ventana con un panel, y volver | ⇧⌘↩ (Ampliar panel) |
| Dar a todos los paneles el mismo tamaño | Igualar paneles (paleta de comandos) |
| Cerrar el panel, la pestaña o la ventana | ⌘W |
| Recuperar el panel que acabas de cerrar | ⇧⌘T |

- Renombra una pestaña directamente en su título: haz doble clic o elige Renombrar pestaña… en su menú contextual.
  Retorno guarda, Esc cancela y un nombre vacío restaura el título automático. Los nombres personalizados sobreviven a la
  salida del shell y a la restauración de sesiones. Los menús contextuales de la pestaña y del terminal también ofrecen
  Nueva pestaña, y el botón **+** de la barra de herramientas también abre una; la fila
  de pestañas no tiene **+** propio.
- **Pestañas entre ventanas.** Arrastra una pestaña hacia abajo fuera de la fila y suéltala para darle su propia ventana,
  o sobre la fila de otra ventana para pasarla allí; sus paneles siguen en marcha. **Ventana ▸ Mover pestaña a una nueva
  ventana** y el menú de la pestaña hacen lo primero, **Ventana ▸ Combinar todas las ventanas** reúne todas las pestañas en
  la ventana de delante. Una pestaña llevada al extremo de una fila que se desplaza arrastra la fila consigo.
- **Ampliar panel** es temporal: no se cierra nada ni se molesta a ningún proceso.
- **Reabrir el panel cerrado** restaura el lugar, el tamaño y el directorio de trabajo del panel — no el programa que se
  ejecutaba en él.
- Cerrar un panel con un comando aún en ejecución pregunta primero (`confirm-close`).
- **Restaurar ventanas.** Sal y vuelve a abrir, y cada ventana regresa con sus pestañas, divisiones, posiciones de los
  separadores y el directorio de trabajo de cada panel (`restore-windows`, activado por defecto). Cada panel inicia un
  proceso nuevo; el texto del terminal y los trabajos en ejecución no se restauran.
- **Preajustes.** Un preajuste es un shell, un directorio y un entorno con nombre, definidos en el archivo de
  configuración. **Shell ▸ Panel nuevo con preajuste** abre uno; mantén ⌥ para abrirlo en una ventana aparte
  ([Presets](../../CONFIGURATION.md#4a-presets)).
- Las ventanas nuevas se abren con `columns` × `rows` celdas (120 × 30 por defecto).

Para volver a la terminal desde otra app, registra en **Ajustes ▸ Teclado y ratón ▸ Atajo global del terminal** una combinación con ⌘ o ⌃, o usa ⌥Espacio (`recall-hotkey = alt+space`). Está desactivada de forma predeterminada. Si Corta está en ejecución, recupera la ventana normal más reciente, aunque esté minimizada. Omite ventanas privadas o con diálogos abiertos. Si ninguna cumple los requisitos, no abre nada. Pulsa otra vez en esa ventana para volver a la app anterior si sigue abierta.

<a id="quick-jump-and-git-worktrees"></a>

### Salto rápido y árboles de trabajo de Git

Pulsa ⇧⌘J o elige **Ventana ▸ Salto rápido…**. Escribe un proyecto, rama, programa, directorio o servidor SSH. Selecciona con ↑↓ y pulsa Retorno para realizar la acción de la derecha, ya sea enfocar un panel, localizar un fallo, abrir un espacio guardado o iniciar un shell en una carpeta. Esc cierra la lista.

**Árboles de trabajo Git** muestra solo los árboles detectados en directorios locales confirmados de paneles activos. Con HEAD separado aparece el ID corto del commit. Corta lee metadatos sin ejecutar Git. Las carpetas recientes requieren el historial de directorios.

![Árboles de trabajo de Git main y fix/login en el salto rápido](../../brand/quick-jump.png)

<a id="workspaces"></a>

## Espacios de trabajo

Organiza las pestañas y los paneles de un proyecto en una ventana y elige **Archivo ▸ Guardar ventana actual como espacio de trabajo…**.
Usa un nombre con algún carácter visible. Los nombres deben ser únicos, sin distinguir entre
mayúsculas y minúsculas. Comprueba en el esquema numerado la carpeta inicial o la acción manual
de cada panel. Corta recuerda los nombres que has dado a las pestañas, la proporción de las
divisiones, el tamaño de la ventana, la pestaña activa y el panel que recibirá el foco en cada
pestaña. Puedes seguir usando ventanas normales junto con los espacios de trabajo.

<a id="switch-projects"></a>

### Cambiar de proyecto

Pulsa **⌥⌘P** o elige **Ventana ▸ Espacios de trabajo**. El menú funciona incluso con todas las ventanas
de terminal cerradas. El botón de espacios de trabajo está junto a «Conectar» por defecto
en la barra de título. Si la ventana es estrecha, deja el puntero sobre el botón para ver el nombre completo.

![La lista con dos espacios abiertos y tres cerrados](../../brand/workspace-switcher.png)

- **Abiertos** ordena las ventanas por uso reciente y deja la actual al final. Al volver, se conservan
  las tareas en curso, la pestaña, el foco, el borrador, la selección y la posición de desplazamiento.
  **⌥⌘B** vuelve al espacio anterior. Púlsalo de nuevo para alternar entre dos proyectos.
  Desde una ventana normal, vuelve al último espacio activo.
- **Cerrados** muestra las disposiciones por nombre. Al abrir una se inician nuevos intérpretes
  locales de comandos. Si un cierre espera confirmación, volverás a esa pregunta.
- Escribe el nombre o parte de una ruta guardada. Para distinguir carpetas con el mismo nombre se
  muestran las carpetas superiores. `+3` indica otras tres carpetas iniciales. Desplázate con ↑ y ↓
  y confirma con Retorno. Si todos los espacios están cerrados y la búsqueda está vacía, elige primero
  una disposición. También puedes buscar desde la paleta de comandos (**⇧⌘P**).
- Esc cancela primero la composición de texto, después borra la búsqueda y por último cierra la lista.
  Un clic fuera también la cierra sin pasar ese clic al terminal.

La paleta de comandos muestra dónde se ejecuta cada agente, por ejemplo **Dev › Build › Panel 2**.
En las ventanas normales, la etiqueta empieza por la pestaña. **⌥⌘J** recorre los paneles que esperan
tu intervención por orden de llegada.

<a id="update-or-reopen-a-layout"></a>

### Guardado en tiempo real y reapertura

Los espacios de trabajo abiertos se guardan automáticamente mientras trabajas (con una breve pausa y al instante al cerrar la ventana o salir).
Las pestañas nuevas o cerradas, divisiones, proporciones, tamaño de ventana, títulos personalizados, pestaña seleccionada, panel activo y directorios locales confirmados (`cd`) se conservan sin necesidad de actualización manual.

Si falla el guardado al salir o tarda demasiado, puedes cancelar la salida y volver a intentarlo. Si sales, podrías perder los últimos cambios.

- **⌘W** cierra el panel o la pestaña actual y lo quita del espacio de trabajo. Al cerrar el último panel se cierra la ventana conservándolo.
- **⇧⌘W** o el botón de cierre guarda y cierra el espacio entero con todas sus pestañas abiertas para reabrirlo desde **⌥⌘P**.
- Las conexiones remotas y los preajustes siguen siendo manuales; las tarjetas sin conexión, el uso único de la carpeta de inicio y un `ssh` escrito a mano preservan el inicio guardado.
- Elige **Archivo ▸ Guardar la disposición actual como…** para conservar una copia independiente y asociar la ventana a un espacio nuevo.

Antes de abrir un espacio, Corta comprueba que todas las pestañas quepan en la pantalla. Si falta sitio,
consulta el número, el nombre y el tamaño mínimo de cada pestaña afectada. Reduce el tamaño de letra o
prueba con una pantalla más grande. Si una carpeta no está disponible, puedes reintentar la apertura,
elegir otra o usar la carpeta de inicio una sola vez. Las conexiones y los preajustes esperan tu elección.
Una carpeta alternativa abre un intérprete local. En cada tarjeta, usa **Tab** o **⇧Tab** y confirma con Retorno.
Las decisiones puntuales conservan la disposición guardada. Al restaurar la ventana, los paneles pendientes
siguen esperando.

<a id="reuse-a-layout-in-another-folder"></a>

### Reutilizar una disposición en otra carpeta

En el menú **…** del espacio de trabajo, elige **Reutilizar disposición en otra carpeta…**. Selecciona la carpeta
de origen y una carpeta de destino que ya exista. Pulsa **Previsualizar cambios** para
revisar la carpeta inicial de cada panel. La vista previa usa la última disposición guardada.

**Abrir temporalmente** abre una ventana normal. **Guardar como nuevo espacio de trabajo** crea una copia
independiente. Si has movido el proyecto, elige **Cambiar rutas del espacio de trabajo…** y confirma con
**Actualizar directorios de inicio**.
Si mueves una carpeta del espacio de trabajo, revisa la ruta sugerida antes de confirmar.

Revisa los enlaces y las rutas que salen del proyecto. Si falta una carpeta, elige otra
o selecciona **Dejar pendiente**. Un panel local pendiente solo ofrece elegir carpeta: no
arranca en Inicio ni conserva el destino sin confirmar. Corta no mueve archivos.

<a id="move-tabs-and-manage-saved-layouts"></a>

### Mover pestañas y gestionar disposiciones

Arrastra una de varias pestañas fuera de la ventana para crear una ventana normal. Si es la única pestaña,
arrastrarla a un espacio vacío mueve toda la ventana. Al soltar una pestaña en otra ventana, sus tareas
continúan. Ambos espacios guardan los cambios automáticamente. Si mueves la última pestaña,
se cierra la ventana de origen y se conserva su última disposición.

**Ventana ▸ Combinar todas las ventanas** mantiene la pestaña seleccionada y omite las ventanas con cuadros de diálogo adjuntos.
Si hay espacios de trabajo, revisa el destino y los espacios que se cerrarán. Con ambos tipos de ventanas
abiertos, desde una ventana normal puedes elegir **Fusionar solo las ventanas normales**. El espacio de destino guarda las pestañas importadas. Los espacios cerrados conservan su disposición.

En el menú **…** de una fila o en **Ventana ▸ Espacios de trabajo ▸ Gestionar espacios de trabajo…** puedes consultar la disposición y las rutas completas (⌘I),
cambiar el nombre (⌘R) o eliminar el espacio (⌘Delete). En **Ajustes ▸ Privacidad y seguridad ▸ Datos locales** puedes revisar el total y la
lista antes de borrarlos todos. Las ventanas abiertas quedan como ventanas normales. Se conservan los archivos
del proyecto, la restauración de ventanas, el historial y las copias de edición remota.
Los nombres y las rutas locales confirmadas se guardan sin cifrar en `workspaces.json`.

**Disposición de las ventanas antes de actualizar.** Antes de sustituir por primera vez un archivo `state.json`
legible en el formato anterior, Corta guarda una copia en `state.pre-v2.json`. Si ya hay una copia y su
contenido es distinto, Corta deja ambos archivos intactos.

Al borrar todos los espacios de trabajo solo se eliminan las disposiciones guardadas y los marcadores de
sus carpetas (`workspace-folders.plist`). Si desactivas `restore-windows`, Corta elimina el archivo
`state.json` actual y el marcador `restore-in-progress` la próxima vez que guarde la disposición de las
ventanas o cuando salgas de la aplicación. Ninguna de las dos acciones elimina `state.pre-v2.json`,
`state.failed-restore.json` ni `state.unread.json`. Estas copias de recuperación pueden contener rutas
confidenciales y no caducan.

<a id="restore-a-v192-layout"></a>

**Volver manualmente a v1.9.2.** Esta versión omite las ventanas guardadas en los formatos 3 y 4.
Sal de Corta y abre `~/Library/Application Support/Corta/`. Continúa solo si encuentras `state.pre-v2.json`. Haz copias
de seguridad por separado de ese archivo y del `state.json` actual. Mueve el `state.json` actual a otra
carpeta y copia `state.pre-v2.json` con el nombre `state.json` en la carpeta original. Abre v1.9.2 con
`restore-windows` activado. Solo puedes recuperar la disposición anterior de las ventanas. Este procedimiento
no convierte los espacios de trabajo de la V2 ni recupera los procesos que estaban en ejecución.

<a id="mobile-simulators"></a>
## Simuladores móviles

[Crear un dispositivo y buscar apps](#simulators) · [Permisos del simulador](#simulator-cli-permissions)

Pulsa el teléfono en la barra de herramientas y elige un dispositivo o «Nuevo simulador». iOS requiere un entorno de ejecución de Xcode compatible. Para Android instala el SDK, el emulador y una imagen del sistema. Con una versión compatible de Xcode, el marco del iPhone Duo incluye los controles de Apple para girar, plegar, abrir parcialmente y desplegar el dispositivo. Sin marco puedes pulsar «Plegar» o «Desplegar». Detén la grabación antes de cambiar de pantalla y empieza otra después.

Los cuatro botones de Duo tienen el mismo ancho y sus iconos permanecen verticales. Pasa el puntero por el nombre del dispositivo para ver el estado. El naranja indica que está arrancando o esperando la primera imagen. A 1×, desliza brevemente hacia abajo con rapidez para cerrar el cajón de aplicaciones en los lanzadores Pixel y Launcher3 compatibles. Salvo en el modo de ahorro de energía, la vista previa usa más píxeles para mejorar el texto pequeño.

En versiones compatibles, la vista previa amplía el teléfono plegado sin cambiar la resolución de las capturas. En iOS 27.3, la pantalla puede quedar negra al cambiar de panel o mostrar el contenido al revés al cerrar el teléfono en horizontal. Espera a que el texto se lea correctamente antes de tocar la pantalla o hacer una captura. Al cerrar el dispositivo tras dos giros, el contenido puede quedar de lado.

Después de girar o plegar el dispositivo, vuelve a consultar la posición del control con `find`. Las coordenadas de los toques y deslizamientos de la CLI parten de la esquina superior izquierda de la pantalla visible.

Al ocultar la barra lateral, el dispositivo sigue en marcha. **Apagar** lo detiene para todas las ventanas y apps. Termina de exportar las grabaciones antes de reiniciar un dispositivo, borrar sus datos o eliminarlo. Si cambia la selección antes de confirmar, actualiza la lista y vuelve a comprobar el destino. Corta conserva las imágenes de disco de Android si no puede confirmar que el dispositivo se ha apagado o comprobar que coinciden el índice, el directorio y el ID del dispositivo. Usa Android Studio para gestionar los AVD guardados en ubicaciones personalizadas.

Android solicita 2 GiB de RAM para el sistema invitado de forma predeterminada y conserva la resolución y la frecuencia de actualización. Para usar scripts o agentes de IA, activa `simulator-cli`, desactivado por defecto, y abre un panel nuevo.

Si `corta sim capabilities` incluye `pinch`, usa `corta sim pinch out` para ampliar el contenido de la app de iOS y `corta sim pinch in` para reducirlo. El gesto del trackpad ajusta la vista previa.

En Android con sensor de bisagra, elige la posición o el ángulo en las opciones de visualización. Girar conserva el bloqueo de rotación. Arrastra con Opción para simular dos dedos.

Haz doble clic con Comando pulsado o separa dos dedos en el trackpad para ampliar. Pulsa el factor de zoom en la cabecera para ajustar la vista. La vista previa de Android solicita más píxeles hasta la resolución de la pantalla activa. Las capturas conservan la resolución del dispositivo.

Consulta `corta sim status --json` en el mismo panel y usa `--expect-udid` + `--selection-epoch` para detectar cambios de selección. Si recibes `DEVICE_CHANGED`, vuelve a comprobar el destino. Para indicar ángulos intermedios en Duo con `corta sim hinge` necesitas el [ejecutor de pruebas](../../../scripts/simulator-runner/README.md) opcional para iOS 27.3 o posterior.

[Configuración y comandos](../../CONFIGURATION.md#simulator-testing) · [Mediciones](../../PERFORMANCE.md#android-emulator-measurements)

<a id="text-fonts-and-themes"></a>

## Texto, fuentes y temas

- **Fuente.** Ajustes ▸ Apariencia ▸ Fuente muestra la monoespaciada del sistema (predeterminada) y cada familia
  monoespaciada instalada que Corta puede colocar en su cuadrícula, en dos grupos: Fuentes de Apple (incluidas con macOS,
  o las fuentes bajo demanda de Apple una vez descargadas en Catálogo Tipográfico) e Instaladas por ti. La línea bajo el
  menú dice de dónde viene la fuente elegida y si trae sus propios caracteres CJK — una familia así dibuja también letras
  y símbolos con su diseño CJK, por ejemplo una `~` elevada. `font-family` en el archivo de configuración es el mismo
  ajuste. `font-size` es 13 pt por defecto, de 10 a 24 pt en puntos enteros. La página muestra una vista previa de la
  fuente, los colores y el cursor.
- **Grosor e interlineado.** El grosor es Ligera, Normal (predeterminado) o Media; una fuente sin ese grosor usa la
  normal, y el texto en negrita es siempre la negrita propia de la fuente. El interlineado va de 1,0 a 1,4 veces el
  tamaño de fuente, 1,18 por defecto; una fuente que necesita una línea más alta la conserva, así que nada se recorta.
  Cada carácter de cada idioma comparte un mismo tamaño de celda y una misma línea base.
- **Caracteres que le faltan a la fuente.** El chino, el japonés y el coreano salen de las fuentes propias de macOS: los
  caracteres han de PingFang SC, PingFang TC, Hiragino Sans o Apple SD Gothic Neo según el idioma del sistema, el kana de
  Hiragino Sans y el hangul de Apple SD Gothic Neo sea cual sea el idioma. Para dibujarlos con una fuente tuya — Menlo para
  las letras y Sarasa Gothic o LXGW WenKai para el chino, por ejemplo —, elígela en **Fuente CJK** (`font-family-cjk`).
  Aparece cualquier fuente instalada con caracteres chinos, japoneses o coreanos, sea monoespaciada o no: solo dibuja esos
  caracteres, centrados en sus dos celdas, y la fuente principal mantiene el tamaño de celda. Los emoji salen de
  Apple Color Emoji — o, con Emoji en Monocromo si es posible, como glifo de texto cuando Apple Symbols o Menlo tienen uno.
  Un carácter ancho se centra en sus dos celdas. Desactiva **Usar otras fuentes para los caracteres que faltan** para ver
  solo la fuente elegida, con un recuadro donde no tenga glifo.
- **Caracteres de ancho ambiguo.** Ajustes ▸ Terminal ▸ Caracteres de ancho ambiguo hace que `±`, `§`, el griego, el
  cirílico y los demás caracteres «East Asian Ambiguous» ocupen dos celdas, para software escrito para terminales CJK.
  Se aplica a la salida escrita después; un shell o editor que mide el texto por su cuenta puede seguir contándolos como uno.
- **Subrayados.** Los programas pueden dibujar subrayados simples, dobles (`SGR 21` o `4:2`) y ondulados (`SGR 4:3`, los
  diagnósticos de Neovim); los punteados y discontinuos se dibujan simples. El texto parpadeante (`SGR 5`) se conserva
  pero no se anima.
- **Zoom.** ⌘= / ⌘− / ⌘0 o un pellizco hacen el texto más grande, más pequeño o vuelven al tamaño configurado, solo en la
  ventana actual. El zoom nunca cambia el archivo de configuración. Los cambios de fuente nunca mueven ni redimensionan la
  ventana: las filas y columnas visibles se reajustan a ella, y lo que sobra de una celda se ve como fondo bajo la última fila.
- **Tema.** Tres temas integrados, `corta`, `solarized` y `mono`, cada uno con variante clara y oscura;
  `appearance = auto` sigue a macOS cuando cambia. Los modos claro y oscuro eligen su tema por separado en
  Ajustes → Temas — un Solarized claro junto a un Corta oscuro es `theme = light:solarized,dark:corta`. Un cambio funde
  la ventana hacia sus nuevos colores. Puedes definir tu propio tema con
  **Visualización ▸ Editor de temas…** o en el archivo de configuración, o heredar de uno y cambiar unos pocos colores
  ([Themes](../../CONFIGURATION.md#4-themes)).
- **Botones.** Las acciones principales usan el color de acento de macOS. Corta elige texto claro u oscuro según el fondo. Cambiar el tema del terminal no altera el color de los botones. En una ventana inactiva, un botón puede verse gris aunque la acción esté disponible. Cuando el vidrio pierde el color, los segmentos y símbolos seleccionados se adaptan al aspecto claro u oscuro de la ventana.
- **Unicode.** El texto chino, japonés y coreano ocupa dos columnas y se alinea con todo lo demás; los emoji, las marcas
  combinantes, las banderas y las secuencias de emoji son un grupo cada uno. Los caracteres que le faltan a la fuente
  salen de las fuentes de respaldo del sistema. Las secuencias estandarizadas de presentación emoji (un carácter de texto
  seguido de VS16, como ⚠️ o ✍️) ocupan dos columnas; la presentación de texto sigue siendo estrecha.
- **Métodos de entrada.** Pinyin, kana, hangul y todos los demás métodos de entrada de macOS componen en su sitio, con la
  ventana de candidatos junto al cursor.
- **Color verdadero.** Color de 24 bits, la paleta de 256 colores, negrita, cursiva, subrayado, tachado, atenuado e invertido.
- **⌥ como Meta.** Desactivado por defecto, para que ⌥ escriba los caracteres de la distribución de teclado. Pon
  `option-as-meta = true` para teclas Meta al estilo de Emacs.
- **Campana.** Un destello del panel (`bell = visual`) o un sonido (`bell = audible`).

En **Ajustes ▸ Teclado y ratón**, ambas teclas ⌥ usan `inherit` y siguen `option-as-meta`, desactivado de forma predeterminada. Con `left-option = meta` la izquierda envía un prefijo Esc. Con `right-option = text` la derecha permite escribir acentos.

**Visualización ▸ Diagnóstico de fuentes…** indica el tamaño de celda, las fuentes reales y los glifos ausentes en ocho muestras del panel activo, con caracteres latinos, han, kana, hangul, emoji y tres símbolos Nerd Font. No admite ligaduras entre celdas.

<a id="private-sessions-and-sharing"></a>

## Sesiones privadas y uso compartido

Elige **Archivo ▸ Nueva ventana privada** (⇧⌘N). Las pestañas y divisiones heredan la privacidad. Corta las excluye de la restauración, los diseños guardados, la reapertura, la búsqueda compartida y los fallos recientes. Omite los directorios y servidores SSH recientes, los avisos de programas, las transferencias a agentes y las credenciales de la CLI del simulador. Pide al shell que evite el historial en disco. Los scripts y servicios remotos pueden conservar registros.

Desde una ventana privada, **Proyectos remotos…** usa un panel independiente. SSH y SFTP siguen siendo privados. Guardar o eliminar un proyecto de forma explícita cambia la lista compartida. La edición remota gestionada está desactivada. Las descargas y exportaciones permanecen en disco.

Las ventanas privadas tienen su propio explorador SFTP. Puedes subir y descargar archivos manualmente,
usar Vista rápida y compartir archivos. Al cerrar la ventana, Corta no puede retirar las copias que ya hayan guardado otras apps.

**Ajustes ▸ Privacidad y seguridad ▸ Mantener las copias automáticas solo en esta Mac**

En las ventanas normales, las copias automáticas se quedan en este Mac de forma predeterminada. Para copiar solo de forma manual, usa `copy-on-select = false`. `copy-on-select-local-only = false` permite usar el portapapeles universal. En privado se bloquean las copias automáticas y la escritura de programas incluso con `allow-clipboard-write = true`. ⌘C copia localmente. Otras apps del Mac podrían leer la copia.

En **Shell ▸ Comandos y salida**, elige **Enviar la selección al panel del agente** o **Enviar la salida del último comando al panel del agente** y un agente local de la misma ventana. La vista previa oculta localmente contraseñas y tokens habituales, URL con credenciales, claves privadas y rutas personales. Puedes omitir el origen, ocultar otra ruta literal o desactivar el filtro para esta transferencia. Revisa todo por si se le escapa algún secreto. Al confirmar, solo se añade al borrador, sin enviarlo.

![Vista previa del borrador para el agente con el token de ejemplo oculto](../../brand/agent-draft.png)

<a id="simulator-cli-permissions"></a>

**Permisos del simulador**

La barra lateral funciona sin la CLI, desactivada de forma predeterminada. En **Ajustes ▸ Simuladores**, elige los límites y activa la CLI en el asistente. De entrada se pueden autorizar captura, control e instalación, pero no el apagado. Omite las reglas opcionales de IA para dejar intactos los archivos de las herramientas. En un panel normal nuevo, comprueba la detección y el estado limitado con `corta sim status --json`. Para `run --app` se necesitan control e instalación.
Usa la ruta absoluta de una `.app` para el simulador de iOS o de un `.apk` de Android que ya exista.

En el panel de la herramienta abre **Shell ▸ Terminal y conexión ▸ Permisos del simulador…**, elige permisos y pulsa **Permitir 15 min**. Allí puedes consultar el tiempo restante y elegir **Revocar acceso**. Los ajustes limitan las opciones. Comparten el permiso los procesos con las credenciales del panel. Un shell nuevo requiere otro permiso.

<a id="personalizing-the-terminal"></a>

## Personalizar el terminal

<a id="cursor-appearance"></a>

### Aspecto del cursor

Abre Ajustes (⌘,) → Apariencia → Cursor. Elige Bloque, Barra o Subrayado y, si quieres, activa Parpadeo del cursor. El
valor predeterminado es **Bloque, sin parpadeo**. Las tres formas y el interruptor independiente dan seis combinaciones.
En el archivo de configuración son `cursor-shape` y `cursor-blink`. Los cambios se aplican a los paneles abiertos. Los
programas del terminal pueden elegir temporalmente su propia forma y parpadeo mediante DECSCUSR; el parámetro 0 o un
restablecimiento del terminal vuelven a tus valores configurados. El parpadeo se detiene cuando un panel está inactivo,
oculto o mostrando el historial.

<a id="input-source-indicator"></a>

### Indicador de fuente de entrada

El terminal activo muestra una pequeña insignia en la barra de herramientas, arriba a la derecha de la ventana: `A` para
entrada directa confirmada, `中` para chino, `あ` para japonés y `한` para coreano. Las demás fuentes muestran su código de
idioma. Pasa el puntero por encima para ver el nombre completo de la fuente. Una insignia neutra identifica las fuentes
cuyo modo de entrada interno macOS no comunica, incluidos los IME de terceros con su propio cambio a inglés. Corta nunca
adivina ese modo a partir del texto escrito y nunca cambia la fuente de entrada.

Ajustes ▸ Teclado y ratón ▸ Indicador de fuente de entrada permite elegir **Automático** (predeterminado),
**Siempre en el panel activo** o **Desactivado**. El valor predeterminado solo activa el indicador para quienes tienen una
distribución de teclado no latina o un IME activados; las configuraciones solo latinas quedan despejadas. Volver a una
distribución latina deja una `A` discreta sobre un fondo tenue — gris en la barra de herramientas, con el color de texto
del propio tema junto al prompt. Junto al prompt, las distribuciones no latinas y los modos de IME integrados usan un tono índigo
suave; en la barra de herramientas toda fuente es gris y el propio glifo las distingue. Junto al prompt, los colores siguen lo oscuro o claro del tema del terminal en lugar de
macOS. En la barra de herramientas, la insignia permanece mientras se ejecuta un programa — Claude Code, un editor —, ya
que no tapa ninguna salida. En el borde derecho de la línea de comandos, la integración del shell la oculta durante la
ejecución de comandos en modo **Automático**. **Siempre** puede mantenerla durante la salida de los comandos. Ambos modos
de prompt la ocultan mientras lees el historial o usas un programa de pantalla alternativa.

El ajuste **Posición** permite elegir **Barra de herramientas de la ventana** (predeterminado) o
**Borde derecho de la línea de comandos**. La insignia de la barra de herramientas es independiente de los botones de conexión y de nueva pestaña y se queda fija aunque los comandos crezcan o se partan en varias líneas. Desactivarla o elegir la línea de
comandos elimina su hueco y su espacio de separación en la barra de herramientas. En la línea de comandos, los comandos
largos mueven la insignia hacia abajo a un espacio libre, manteniéndola en el borde derecho; se oculta cuando no queda una
fila segura y nunca inserta una línea ni hace desplazarse al proceso hijo. Los colores de entrada directa y de IME aceptan
valores hexadecimales; vacía un campo para el estilo discreto predeterminado.

[Insignia de fuente de entrada china](../../brand/input-source-indicator.png) ·
[Cómo esquiva los comandos largos](../../brand/input-source-long-command.png)

<a id="optional-local-system-status"></a>

### Estado del sistema local (opcional)

Abre Ajustes (⌘,) → Apariencia, activa Mostrar estado del sistema en Barra de estado inferior y elige las métricas que quieres ver: uso de CPU, carga
del sistema, uso de memoria, velocidades de red, espacio libre en disco y estado térmico. Está desactivada por defecto;
cada métrica tiene su propio interruptor. Haz clic en la barra para ver el nombre del equipo local, la versión de macOS,
el chip, el número de núcleos y la memoria total. La barra dice Local incluso en un panel SSH; no supervisa un servidor
remoto. En ventanas estrechas, haz clic para ver todas las métricas elegidas.

La interfaz de red es automática por defecto. Mide una interfaz principal, de modo que el tráfico de la VPN no se suma al
tráfico físico. Escribe en Ajustes el nombre de una interfaz concreta para medir esa. El muestreo se detiene mientras
todas las barras activadas están ocultas. El estado térmico es un informe de macOS de cuatro niveles, no grados.

Las métricas se centran en grupo bajo el terminal, con columnas separadas para descarga y subida. Al estrechar la ventana,
se ocultan en orden la carga, el espacio libre, ambas velocidades de red juntas, la memoria, la CPU y el estado
térmico. «Local» sigue visible. Los indicadores de CPU y memoria son grises por debajo del 75 %, naranjas a partir
del 75 % y rojos a partir del 90 %. La descripción emergente, VoiceOver y los detalles del equipo conservan todas
las métricas seleccionadas.

<a id="creating-and-editing-themes"></a>

### Crear y editar temas

Ajustes → Temas → Nuevo, junto a Modo claro o Modo oscuro, abre un editor gráfico; lo que guardes pasa a ser el tema
de ese modo. Ponle nombre a tu copia, cambia entre las variantes oscura y
clara, y modifica los colores con selectores de color o valores HEX. La vista previa se actualiza sin cambiar las ventanas
del terminal. Guardar tema lo activa y lo guarda; Cancelar mantiene tu tema anterior. Los temas personalizados ofrecen
Editar tema. Restaurar colores de origen restablece la variante actual. Puedes seguir editando el mismo archivo de
configuración a mano. Si ese tema personalizado cambia fuera del editor, vuelve a abrir el editor antes de guardar.

Visualización → Editor de temas abre directamente la edición gráfica de colores. Visualización → Detalles del equipo local
muestra la configuración del equipo sin necesitar la barra de estado opcional. El mismo botón de detalles del equipo está
en Ajustes → Terminal. Las vistas previas de Apariencia siguen al instante los cambios de modo explícitos y muestran la
forma y el estado de parpadeo del cursor elegidos. Los programas del terminal pueden seguir sustituyendo temporalmente el
estilo del cursor.

<a id="compact-tab-indentation-zsh"></a>

### Sangría compacta con Tab (zsh)

Las sesiones locales estándar de zsh cargan automáticamente los hooks incluidos cuando las sugerencias de carpetas o las
sugerencias del historial están activadas (ambas lo están por defecto). No necesitas modificar tus archivos de inicio. Si usas argumentos de zsh
personalizados o has desactivado ese arranque automático, instala o actualiza la integración del shell en
Ajustes → Terminal y abre un shell nuevo. Con esos hooks cargados, Tab en una línea de comandos que solo contiene espacios
inserta cuatro espacios. Tab después de texto de comando mantiene la asignación de autocompletado existente. Es un widget
de ZLE; las tabulaciones de la salida del terminal siguen siendo de ocho columnas, y los programas de pantalla completa
siguen recibiendo la tecla Tab. Sin la integración, el shell mantiene su propio comportamiento de Tab.

<a id="language"></a>

### Idioma

La ayuda y «Acerca de Corta» abren la guía en inglés de `main`. Elige una traducción al principio de la página. El sitio enlaza por separado la guía de la versión publicada si su etiqueta la contiene.

En **Ajustes ▸ General ▸ Idioma de la app**, elige inglés, chino simplificado o tradicional, japonés, coreano,
alemán, francés, español o portugués de Brasil. **Seguir el sistema** usa el idioma que macOS elige para Corta.
Cierra y vuelve a abrir Corta para aplicar el cambio. La región de macOS y la configuración regional del shell no cambian.

<a id="when-a-session-ends"></a>

## Cuando termina una sesión

Un panel conserva su salida cuando el shell termina: la salida se oscurece un poco y un recuadro dice en una frase qué
terminó y cómo — el código de salida, o la señal que lo detuvo. El cursor desaparece, pero el desplazamiento, la
selección, la copia y la búsqueda con ⌘F siguen funcionando alrededor del recuadro. **Nueva sesión** vuelve a iniciar el
shell o el preajuste en el panel; **Cerrar panel** lo cierra. Una sesión SSH conectada directamente indica a qué host
estaba conectada y ofrece **Reconectar** para iniciar una conexión nueva; el código de salida 255 de ssh se explica como
una red caída o un host que dejó de responder. Ambos botones borran la salida anterior — el recuadro lo dice — y la sesión
nueva empieza con el tamaño y el tamaño de letra del panel. Salir de Python u otro programa de vuelta a un shell activo no
termina la sesión del terminal.

Cuando falla la entrada o la salida de una sesión, o un panel deja de dibujarse, el mismo recuadro ofrece **Reintentar**
o, para una conexión, **Reconectar**; el texto de error del sistema está en **Detalles**.

![Sesión finalizada que conserva su última salida y las acciones de recuperación](../../brand/session-ended.png)

<a id="scrollback-search-and-selection"></a>

## Historial, búsqueda y selección

- **Desplazamiento.** El trackpad o la rueda, o ⇧RePág / ⇧AvPág, ⇧Inicio / ⇧Fin. Cada sesión conserva `scrollback-lines`
  líneas de historial (10.000).
- **Búsqueda.** ⌘F abre la barra de búsqueda sobre el historial; ⌘G y ⇧⌘G van a la coincidencia siguiente y anterior.
  **Coincidir mayúsculas** y **`*`** (expresión regular) se activan allí y recuerdan su estado en el archivo de
  configuración (`search-case-sensitive`, `search-regex`). La barra se sitúa arriba a la derecha del panel y se mueve abajo
  mientras el cursor o la coincidencia actual quedarían debajo; en una división estrecha se estrecha en lugar de cubrir el
  panel. Cada panel tiene su propia barra.
- **Selección.** Arrastra para seleccionar, doble clic para una palabra, triple clic para una línea. En una ventana normal, la selección
  terminada se copia al instante (`copy-on-select`); ⌘C también copia. Una copia se confirma con una banda de luz que
  recorre una vez el texto copiado (un único destello suave con Reducir movimiento), o con un aviso si el texto quedó fuera
  de la vista. Dentro de un programa que usa el ratón — `vim`,
  `htop` —, mantén ⌥ al empezar a arrastrar para seleccionar texto de todos modos (`mouse-override-modifier`).
- **Pegar.** ⌘V. El texto pegado se marca como pegado (bracketed paste), así que un shell que lo admite — zsh, fish,
  bash 5.1 o posterior — inserta un comando pegado sin ejecutarlo hasta que pulses Retorno. Un programa puede activar el bracketed paste sin entenderlo realmente, así que Corta avisa antes de pegar un texto que
  contiene un salto de línea en ambos casos. También avisa ante una tubería hacia un shell (o
  `bash <(curl …)` y similares), sudo, un borrado recursivo forzado, una continuación con barra invertida o caracteres
  invisibles / bidireccionales. Revisa las frases de riesgo y la vista previa del texto antes de elegir **Pegar** o
  **Cancelar**; los caracteres ocultos aparecen como códigos del tipo `⟦U+202E⟧`. **No volver a advertir en este panel** dura
  hasta que se cierra ese panel. El valor predeterminado `paste-warning = dangerous` equivale al antiguo `always`. `off` desactiva los avisos normales y mantiene la confirmación en producción. Son patrones prudentes, no un analizador de shell ni una garantía de que el resto del texto sea
  seguro. Un pegado grande que el shell todavía está procesando se puede cancelar con ⌃C: la parte aún no enviada se
  descarta y la interrupción pasa directamente.

  Los pegados de más de 64 KiB se comprueban en segundo plano y la ventana sigue respondiendo. Volver a pegar sustituye el texto que se estaba comprobando. Por encima de 4 MiB no se envía nada y Corta lo indica.
- **Soltar archivos.** Suelta archivos, o archivos que proporciona otra app, sobre un panel para escribir sus rutas entre comillas por el canal de pegado, sin Retorno. Pasar por encima no inicia ninguna descarga. La recepción es asíncrona y deja de esperar a los 120 segundos; los fallos se muestran en el panel. Si mientras tanto cambia la sesión o el grupo de procesos en primer plano, Corta descarta la operación.

  **Un archivo del Finder se usa donde está, y Corta nunca lo elimina. Un archivo que solo otra app puede proporcionar, como una foto o un adjunto de Mail, llega como copia temporal:** guárdalo en otro lugar si quieres conservarlo. La copia se elimina al cerrar su panel, también con su pestaña o ventana, o al salir de Corta. Un programa que siga en marcha ya no podrá leerla, y una ruta copiada a otro sitio dejará de valer. Lo mismo ocurre con las rutas antiguas en el historial de desplazamiento y del shell, y ⇧⌘T recupera un panel sin sus copias. Mover el panel a otra pestaña o ventana las conserva. Si otro programa mantiene un archivo abierto o hay una instantánea del sistema, el espacio puede tardar en liberarse. **Ajustes ▸ Privacidad y seguridad ▸ Datos locales** muestra el espacio y ofrece **Limpiar ahora…**.
- **Clic derecho.** El panel en el que haces clic ofrece Buscar… y Copiar salida del comando para el comando terminado cuya
  salida contiene la fila pulsada; la copia está desactivada sobre los indicadores, en la pantalla alternativa (programas a
  pantalla completa) y sin integración del shell. Sobre un enlace ofrece Abrir enlace y Copiar enlace; sobre una referencia
  `path:line:column`, Abrir ruta y Copiar ruta. Abrir usa las mismas comprobaciones de enlaces, el editor configurado y la
  confirmación remota que un clic. Los programas con informes de ratón siguen recibiendo los clics derechos.
- **Exportar texto…** (⇧⌘S) guarda la selección — o, sin selección, todo el historial y la pantalla — en un archivo.
- **Borrar.** Tres comandos, porque descartan cosas distintas:

  | Comando | Pantalla | Historial | Modos y colores |
  | --- | --- | --- | --- |
  | Borrar pantalla (⌘K) | borrada; se conservan el indicador listo del shell y la entrada | conservado | conservados |
  | Borrar historial | conservada | descartado | conservados |
  | Restablecer terminal | borrada | descartado | restablecidos |

  Con la integración del shell, Borrar pantalla lleva arriba el indicador listo y toda su entrada, y conserva el cursor de
  edición, los saltos de línea, los colores y los caracteres anchos. No envía ninguna tecla ni ejecuta nunca la entrada. Un
  indicador que aún se está imprimiendo, un comando en ejecución o un shell sin marcas de indicador listo mantienen el
  borrado normal con vuelta a la esquina superior izquierda. Los programas en la pantalla alternativa, como vim, quedan
  intactos; también un editor cuyo indicador ya pasó al historial, para no borrar parte de su entrada.

  Borrar historial y Restablecer terminal preguntan primero e indican cuántas líneas descartarían — salvo que el
  historial esté vacío o que `confirm-close = false` desactive la pregunta.

<a id="inspect-a-failed-command"></a>

### Inspeccionar un fallo

En **Ventana ▸ Fallos recientes…**, elige con ↑↓ y pulsa ⌘I (**Ver errores**) para agrupar errores repetidos por archivo con línea y columna. Retorno salta al comando. **Abrir en el editor** usa `open-file-command`. Las rutas relativas parten del directorio local original. En remoto necesitas una ruta absoluta y la conexión al mismo servidor. **Copiar contexto** copia solo en este Mac. **Borrador de IA…** muestra el fragmento filtrado, el nombre del panel y el estado de salida antes de añadirlos al borrador.

<a id="keyboard-copy-mode"></a>

### Modo de copia con teclado

Termina la composición y cierra **Redactar texto…**. Elige **Edición ▸ Alternar el modo de copia con teclado**. Muévete con flechas o `hjkl`, por palabras con `w b`, a los extremos de la línea con `0 $`, del documento con `g G` y por páginas con Re Pág y Av Pág. `v` o Espacio, ⇧V y ⌃V seleccionan por caracteres, líneas lógicas o rectángulos. `t` selecciona una URL, referencia de archivo o palabra. `[`, `]` y `o` seleccionan la salida completada anterior, siguiente o actual. `y` o Retorno copia y sale. Esc o `q` sale sin copiar. Se recuperan la posición y la selección que siga disponible.

<a id="reuse-a-recent-argument"></a>

### Reutilizar un argumento reciente

Con **Edición ▸ Reutilizar un argumento reciente…**, filtra rutas, hashes y ramas de Git, contenedores, pods, puertos e ID de solicitudes o trazas del panel. Revisa las comillas y pulsa **Añadir al borrador**. Se añade un argumento al borrador del panel sin escribir en el shell ni crear otro historial. Se omiten líneas con indicios comunes de credenciales.

Ambas consultas revisan bajo demanda hasta 2048 filas físicas y 384 000 celdas recientes. Omiten líneas lógicas incompletas o de más de 4096 bytes UTF-8. Muestran hasta 100 diagnósticos u 80 argumentos distintos. Si cambia el texto o la sesión, vuelve a seleccionar.

<a id="links-and-file-references"></a>

## Enlaces y referencias a archivos

- **Las URL** muestran su destino y la indicación de ⌘-clic al pasar el puntero, y se abren con ⌘-clic; pon
  `link-activation = click` para abrirlas con un clic normal. Mantén ⌘ sobre un enlace — incluido uno que un programa marca
  explícitamente (OSC 8, como imprime `ls --hyperlink`) — para subrayarlo y ver su destino real en una descripción
  emergente antes de hacer clic; el clic en sí lo abre al momento.
- **Referencias a archivos.** Un `path:line:column` en la salida de un programa — un error de compilación, una prueba
  fallida — se abre en tu editor con ⌘-clic. Indica a Corta qué editor con `open-file-command`, empezando por la ruta
  completa del editor, por ejemplo
  `open-file-command = /usr/local/bin/code --goto {file}:{line}:{column}`
  ([Following a file reference](../../CONFIGURATION.md#following-a-file-reference)).

Abrir cualquier referencia a un archivo requiere un `open-file-command` configurado. Corta nunca abre archivos derivados
de la salida con su aplicación predeterminada del sistema: algunos tipos de archivo ejecutan código al abrirse.

Un clic solo abre el destino mostrado en la ayuda emergente. Si la salida cambió el texto bajo el puntero, ese clic solo actualiza la ayuda; revísala y vuelve a hacer clic. Las referencias `path:line:column` siguen requiriendo ⌘-clic con cualquiera de los ajustes de `link-activation`.

<a id="shell-integration"></a>

## Integración del shell

La integración del shell permite a Corta ver dónde empieza y termina cada comando. Instálala desde
**Ajustes ▸ Terminal ▸ Integración del shell**: añade un bloque marcado al archivo de inicio de tu shell — `~/.zshrc`;
para bash, tanto `~/.bashrc` como `~/.bash_profile` (o el archivo de inicio de sesión que lea bash); o
`~/.config/fish/config.fish` — y **Quitar** elimina exactamente ese bloque. El bloque del archivo de inicio solo se instala
cuando pulsas el botón. Las sesiones locales estándar de zsh también cargan automáticamente los hooks incluidos con Corta,
sin editar tus archivos de inicio, cuando **Sugerencias de carpetas (zsh)** o **Sugerencias del historial (zsh)** está activado (la opción predeterminada). Los
argumentos de zsh personalizados, bash, fish y los shells remotos no usan este arranque automático. Instala hooks
compatibles en esos shells para tener allí los límites de los comandos.

Cuando Ajustes indica que la integración está desactualizada, elige **Actualizar** y abre un shell nuevo. Actualizar solo
la app no sustituye un bloque instalado anteriormente en un archivo de inicio.

Con los hooks cargados, de forma automática o mediante el archivo de inicio:

- **Marcas de prompt.** Una línea fina a la izquierda de cada prompt, verde cuando el comando tuvo éxito y roja cuando
  falló. Un Retorno vacío no dibuja ninguna línea ni crea una entrada completada en el historial de comandos.
- **Saltos.** ⌘↑ / ⌘↓ se mueven entre comandos y también se detienen en las marcas que un programa pone con
  `OSC 1337;SetMark` de iTerm2; ⇧⌘↑ / ⇧⌘↓, entre los que fallaron. El estado de salida 130 cuenta como interrumpido, no como fallo.
- **La salida de un comando.** Desde la paleta de comandos: **Copiar la salida del último comando**,
  **Instantánea de la salida del comando en ejecución** (lo que una compilación ha impreso hasta ahora),
  **Exportar salida del comando…** a un archivo, y **Abrir referencia de archivo en la salida del comando**, que abre el
  último `path:line` que imprimió.

<a id="search-output-across-windows"></a>

### Buscar salida en varias ventanas

Salto rápido localiza paneles y proyectos. El historial busca comandos y ⌘F busca en el búfer del panel actual.

- **Buscar en el espacio de trabajo.** En una ventana de terminal, elige **Ventana ▸ Buscar en el espacio de trabajo…**. Un
  espacio de trabajo guardado busca en sus paneles activos; una ventana normal busca en sus propias pestañas. Escribe una frase
  literal y pulsa Retorno. La búsqueda no distingue mayúsculas de minúsculas, sigue los ajustes de línea suaves y funciona aunque
  el shell no haya informado el estado de salida. El número de fila distingue líneas idénticas en un mismo panel. Cada línea que
  coincide aparece una vez. Haz clic en ella o usa ↑, ↓ y Retorno para seleccionar su última coincidencia. Esc cierra el panel.

  Cada página muestra hasta 100 líneas. **Buscar en registros anteriores** reemplaza la página actual por las coincidencias más
  antiguas. Haz clic en **Buscar** para empezar de nuevo. Se omiten los paneles en espera de inicio. Un panel en la pantalla
  alternativa queda pendiente y **Buscar en registros anteriores** lo reintenta cuando el shell vuelve. El panel también informa
  de líneas largas omitidas. Si el texto original cambió o caducó, vuelve a buscar. No se guarda historial de búsqueda.

  **Todas las ventanas** incluye otras ventanas. Los paneles privados se excluyen siempre. Combina palabras para filtrar servidor, carpeta y programa en primer plano. **Comandos fallidos** y **Último comando** requieren las marcas de prompt, inicio de salida y finalización. Si faltan los límites, busca en **Toda la salida**. El botón de copia de un resultado copia la salida completa correspondiente solo en este Mac.

- **Fallos recientes.** Elige **Ventana ▸ Fallos recientes…** o busca la acción en la paleta de comandos. Cada fila muestra el
  espacio de trabajo (si lo hay), la pestaña, el panel, el estado de salida y la hora. Cuando dos pestañas comparten título en la
  misma ventana, el número de pestaña las distingue. Haz clic en una fila o usa ↑, ↓ y Retorno para mostrar el comando en su
  pestaña actual. El comando permanece en el historial y Corta no envía texto ni Retorno al shell. Pulsa ⌘R para actualizar o
  Esc para cerrar la lista.

  Esta vista revisa los últimos 512 registros retenidos por panel activo, hasta el límite de historial configurado, y lista los
  100 fallos más recientes. El estado 130 cuenta como interrumpido; la falta de estado es desconocida. El resumen cuenta aparte
  los comandos en ejecución y marca los paneles sin historial. Una lista vacía puede significar que el shell no informó estados.
  Las entradas pueden caducar tras borrar, reiniciar la sesión o expulsarse del búfer de desplazamiento. Hay que cerrar la
  pantalla alternativa para volver a un prompt detrás de ella. ⌥⌘J sigue llevando **Al siguiente panel en espera**.

  ![Dos comandos fallidos en espacios de trabajo separados con pestañas llamadas Build](../../brand/recent-failures.png)
- **Historial de comandos.** **Buscar en el historial de comandos…** muestra cada comando con su hora, su estado de salida
  y su directorio; **Rellenar** lo devuelve al prompt y **Ejecutar** lo vuelve a ejecutar (`command-history-limit`). Un
  comando que la lista no puede mostrar entero — de más de una línea, cortado en el borde de la fila o con una tabulación —
  o cuyo texto cambió desde que la lista lo mostró se rellena en lugar de ejecutarse, para que quede completo en el prompt
  y se ejecute cuando pulses Retorno.
- **Ventanas de historial y Acerca de.** El historial de comandos se abre centrado sobre la ventana que lo invoca, dentro
  del área útil de su pantalla; **Corta ▸ Acerca de Corta** se abre en el centro de esa pantalla, como la ventana Acerca de
  de otras apps. Una ventana ya abierta se queda donde la moviste. El tamaño
  fijo del historial mantiene visibles la búsqueda y los filtros de directorio / proyecto / estado / host; un resultado vacío
  muestra **Sin comandos** y el número de resultados.
- **Notificaciones de tareas largas.** Con `notify-on-long-task = true`, un comando que tardó más de
  `notification-threshold` segundos (30) envía una notificación al terminar **mientras su ventana no es la ventana activa**,
  siempre que macOS haya concedido a Corta permiso de notificaciones. Actívalo en Ajustes ▸ General y comprueba allí el
  estado del permiso. Haz clic en la notificación para saltar al comando.

Sin integración del shell, estos comandos se desactivan en lugar de no hacer nada en silencio, y las notificaciones
recurren a una estimación basada en la escritura y la salida.

<a id="the-working-directory"></a>

## El directorio de trabajo

Corta conoce el directorio en el que está tu shell cuando el shell lo comunica (la integración del shell lo hace). Desde la
paleta de comandos:

- **Mostrar el directorio de trabajo en el Finder** y **Copiar la ruta del directorio de trabajo**.
- **Cambiar al directorio superior** y **Cambiar a la raíz del proyecto** (la carpeta más cercana con `.git`) escriben el
  `cd` por ti — solo cuando no se está ejecutando ningún comando y el prompt está vacío.
- **Abrir el directorio superior en un nuevo panel** y **Abrir la raíz del proyecto en un nuevo panel** dividen el panel
  con un shell iniciado allí.

El icono de carpeta de la barra de título también es el directorio: arrástralo, o haz ⌘-clic en él para ver la ruta. Con
`directory-history` activado (por defecto), Corta registra los directorios locales en los que se ejecutaron tus comandos.
Usa ⇧⌘J para buscar los directorios recientes. **Ajustes ▸ Privacidad y seguridad ▸ Historial** muestra cuántos hay y los borra.

<a id="directory-suggestions-zsh"></a>

## Sugerencias de carpetas (zsh)

Corta incluye sugerencias de carpetas, activadas por defecto en las sesiones locales estándar de zsh. Escribe `cd ` para
ver las carpetas del directorio actual en un panel compacto junto a tu entrada. Aparece debajo de la entrada cuando hay
sitio, o encima cerca del borde inferior del panel. Una cápsula de cristal redondeada, con fondo tintado y borde, lo
distingue de la salida anterior; puede tapar un poco esa salida durante un momento y no reserva filas del terminal. Sigue escribiendo para filtrar las carpetas;
junto al cursor aparece un sufijo tenue. Por ejemplo, `cd De` puede sugerir `Developer/`. Las sugerencias son vistas
previas: no forman parte de tu comando hasta que las aceptas.

![Panel de carpetas candidatas junto a cd, con marcas de comandos correctos, fallidos e interrumpidos](../../brand/directory-suggestions.png)

Mientras hay una sugerencia visible:

| Tecla | Acción |
| --- | --- |
| Izquierda / Derecha | Seleccionar la carpeta anterior / siguiente en lugar de mover el cursor de entrada. |
| Tab | Completar la entrada con el directorio seleccionado, sin ejecutarlo. Sustituye al autocompletado nativo con Tab mientras las sugerencias están visibles. |
| Esc | Cerrar las sugerencias de la entrada actual. Pulsa Esc antes de usar Izquierda / Derecha para editar el comando, u otra vez para la acción de Esc del propio shell. Con `bindkey -v`, la misma pulsación también entra en el modo de comandos. |
| Arriba / Abajo | Mantener la navegación normal por el historial de comandos del shell. |
| Mayús+Tab | Pasar a la asignación configurada en el shell. |
| Retorno | Ejecutar solo la entrada real; nunca aceptar automáticamente una sugerencia tenue. |

Puedes filtrar rutas relativas, subdirectorios y rutas `~/`. Cuando Tab rellena una carpeta que termina en `/`, sus
subdirectorios pasan a ser los siguientes candidatos; repite para formar una ruta más profunda y pulsa Retorno cuando quieras
ejecutar `cd`. Solo se ofrecen carpetas, así que una carpeta que solo contiene archivos no tiene más candidatos. Las
carpetas ocultas aparecen cuando escribes un punto como
prefijo. Las expresiones de shell complejas mantienen el autocompletado nativo. Bash y fish conservan su propio
autocompletado; las sugerencias solo aparecen en un shell que Corta inició con sus hooks automáticos de zsh, nunca en
máquinas remotas ni en comandos de shell personalizados, aunque la integración del shell esté instalada.

**Opcional: desactivarlas.** En **Ajustes ▸ Terminal ▸ Shell**, desactiva **Sugerencias de carpetas (zsh)**, o pon esto en
tu archivo de configuración:

```ini
directory-completion = false
```

Esto desactiva de inmediato las sugerencias de Corta y la interceptación de teclas, y deja disponibles la edición y el
autocompletado nativos del shell. Vuelve a abrir el shell después de reactivarlas. No hay ningún bloque de archivo de
inicio que borrar para los hooks locales automáticos. Si además instalaste la integración del shell manualmente, su botón
**Quitar** elimina ese bloque aparte; no hace falta quitarlo para desactivar las sugerencias de carpetas.

<a id="history-suggestions-zsh"></a>

## Sugerencias del historial (zsh)

En una sesión local estándar de zsh, al escribir el comienzo de un comando anterior aparece el resto, tenue, tras el cursor.
Gana el comando de una sola línea más reciente que coincida. Por ejemplo, tras ejecutar `git status`, escribir `git st`
sugiere `atus`. La indicación es solo una vista previa hasta que la aceptes.

![El resto de un comando del historial local de zsh, tenue tras el cursor](../../brand/history-suggestions.png)

| Tecla | Acción mientras la indicación está visible |
| --- | --- |
| Derecha / Fin | Añadir el resto sugerido al final de la entrada, sin ejecutar. |
| Esc | Cerrar la indicación hasta que cambie la entrada. Con `bindkey -v`, la misma pulsación también entra en el modo de comandos. |
| Tab / Mayús+Tab / Arriba / Abajo | Mantener la completación y el historial normales del shell. |
| Retorno | Ejecutar solo la entrada real. |

Una entrada vacía, el cursor en medio de la línea y las entradas de historial de varias líneas no muestran indicación.
`cd ` mantiene las sugerencias de carpetas mientras están activadas y recibe indicaciones del historial cuando no lo están.
La composición con un método de entrada oculta las indicaciones y deja disponibles los candidatos del propio método. Si
zsh-autosuggestions está cargado, Corta le deja las sugerencias del historial. Bash, fish, los shells remotos y los comandos
de inicio personalizados conservan su propia edición.

Activadas por defecto. Desactiva **Ajustes ▸ Terminal ▸ Shell ▸ Sugerencias del historial (zsh)** o pon
`history-suggestions = false` para ocultar las indicaciones y recuperar al instante las teclas nativas. Vuelve a abrir el
shell después de activarlas. Las sugerencias de carpetas tienen su propio interruptor. Ambas usan envoltorios de inicio
temporales y no cambian tus archivos de inicio. Corta usa el historial en memoria de zsh, nunca lee `HISTFILE` y nunca
registra ni guarda el texto sugerido. Se omiten los restos de más de 128 caracteres Unicode.

<a id="remote-work-ssh-and-sftp"></a>

## Trabajo remoto: SSH y SFTP

Corta usa el OpenSSH del sistema — tu `~/.ssh/config`, tus claves, tu agente y `ProxyJump` se aplican todos — y no tiene
una implementación propia de SSH.

<a id="preview-or-share-an-sftp-file"></a>

### Previsualizar o compartir un archivo SFTP

Selecciona un solo archivo normal y pulsa Espacio para abrirlo en **Vista rápida**. Para compartirlo, elige
**Compartir…** en el menú contextual. Ambas acciones descargan una copia temporal a través de la cola de
transferencias. Comprueba antes el tamaño del archivo y con quién vas a compartirlo. Puedes cancelar la
descarga en la lista de transferencias.

Al cerrar Vista rápida se libera la copia de la vista previa. Si cancelas la selección del servicio, solo
se libera la copia descargada para compartir. El servicio elegido puede seguir leyendo el archivo después
de que cierres el explorador SFTP. Si no comunica el resultado, la copia temporal puede conservarse más tiempo.
Corta no puede retirar las copias que el destinatario ya haya guardado.

<a id="mark-a-production-or-staging-server"></a>

### Marcar servidores de producción y preproducción

En **Shell ▸ Terminal y conexión ▸ Entornos de servidor…**, escribe `production:api, staging:preview` o usa `server-environments` (valor inicial `none`). Define una regla exacta por servidor o alias SSH. Se ignoran mayúsculas, usuario y puerto. Las conexiones que inicia Corta pueden mostrar producción en rojo y preproducción en naranja.

Confirma cada pegado en producción aunque desactives los avisos normales. Si hay una regla de producción, también se pide confirmación para destinos remotos sin verificar, como ciertas conexiones SSH manuales. Cambiar el destino protegido o el grupo de procesos en primer plano cancela el pegado. El editor remoto gestionado avisa al subir a producción y propone cancelar de forma predeterminada. No se aplica a la escritura directa ni a los scripts.

Ejecutar comandos desde el historial o sobrescribir y eliminar archivos en el navegador SFTP no añade avisos específicos de producción. Comprueba el destino.

<a id="link-a-remote-project"></a>

### Vincular un proyecto remoto

1. Elige **Ventana ▸ Proyectos remotos…** o el menú junto a un espacio de trabajo guardado. Comprueba el nombre. **Carpetas de inicio en este Mac** muestra las rutas locales del diseño guardado.
2. Escribe un host o elige un alias SSH. Un nombre escrito que sigue en la configuración SSH se trata como ese alias. Deja usuario y puerto vacíos para usar tu configuración SSH. Escribe una **carpeta remota** absoluta, como `/srv/My Project`. **Guardar vínculo** guarda estos datos en este Mac. Al reabrir el espacio de trabajo, la conexión sigue siendo manual.
3. Elige **Abrir SFTP…** o **Abrir SSH…** y comprueba el destino. Cancelar permite editar los campos o elegir otro host. Puedes probar un destino antes de guardarlo. Si un alias cambió de nombre, recarga la lista y elige el reemplazo.
4. SFTP abre la carpeta pedida y puede reutilizar una conexión existente. Comprueba la ruta mostrada si una carpeta se movió o se denegó el acceso. Elige **Editar destino…** en la pantalla de error para corregir la carpeta. SSH abre un terminal aparte. Inicia sesión y cambia de directorio tú mismo.

![Un espacio de trabajo local vinculado a una carpeta de proyecto remoto](../../brand/remote-projects.png)

**Revisar copias** compara los archivos locales con las últimas versiones remotas conocidas. Funciona sin conexión, así que no detecta una edición más nueva en el servidor. Una copia cuyo envío se omitió puede seguir teniendo cambios locales. Un archivo en uso puede coincidir ya con la última descarga. La lista distingue copias no verificadas, conflictos y transferencias. Usa los avisos habituales de la edición remota para decidir qué subir. Vuelve a revisar después de hacer cambios.
Cada revisión puede leer 256 MiB en total para el proyecto. Las copias que excedan el límite restante pueden figurar como no verificadas.

**Quitar vínculo…** olvida solo esta asociación. Los vínculos son independientes de los diseños guardados, así que puedes quitar uno después de borrar el espacio de trabajo. También están en **Ajustes ▸ Espacios de trabajo ▸ Proyectos remotos…**.

- **La insignia del host.** Un panel conectado a otra máquina muestra *Remoto:* al principio del título de la ventana.
  Nombra el host y la carpeta cuando el shell remoto los comunica (con la integración del shell instalada allí), y el
  destino que escribiste cuando la conexión vino de la hoja de conexión; si no, indica que el panel es remoto sin saber
  qué host.
- **Reconectar.** Cuando termina una sesión `ssh` o `mosh`, **Reconectar al host** vuelve a ejecutar el mismo comando como
  una conexión nueva.
- **Conectar.** El botón de globo de la barra de herramientas abre **Conectar con un host**, una hoja con un selector
  **Terminal / Archivos (SFTP)**: un terminal por SSH o el explorador de archivos. Escribe el host — un nombre, una
  dirección, `user@host` o un alias de SSH. El campo de host, el selector de modo, las sugerencias y los botones usan superficies
  de cristal redondeadas. Solo se desplaza la lista de hosts. En una ventana pequeña se acorta al expandir **Avanzado**
  para escribir un usuario, un puerto o una clave privada. Vacíos, los
  deciden tu `~/.ssh/config` y los valores predeterminados de OpenSSH. Una clave elegida se ofrece primero, y no se prueban
  otras claves de `ssh-agent`. La hoja muestra las conexiones recientes y los nombres `Host` de tu `~/.ssh/config`. Cada
  conexión reciente muestra el destino, incluido el usuario y el puerto que escribiste, y cuando existen el nombre de la
  clave y el último uso. Pasa el puntero sobre una fila para ver los valores predeterminados. Los hosts que solo aceptan git (`github.com`, o un `Host` con
  `User git`) no aparecen, y la lista indica cuáles. Escribe para acotar la lista, haz clic en uno (o usa ↑ y ↓ desde el
  campo del host) para rellenar los campos, y haz doble clic o pulsa Retorno para conectar. Una conexión de terminal entra
  en la lista reciente cuando se establece — un host que te rechaza o no tiene shell, no. Pasa el puntero sobre un host
  reciente y haz clic en ✕, o haz clic derecho, para olvidarlo; Ajustes ▸ Privacidad y seguridad ▸ Hosts recientes los
  borra todos.
- **Los archivos de este panel.** Abierta desde un panel conectado a otra máquina, la hoja ofrece primero los archivos de
  ese host; pulsa Retorno o **Explorar archivos** para abrirlos.
- **Explorar archivos remotos…** abre un explorador SFTP para el host del panel: listar, subir, descargar, renombrar y
  eliminar. La primera conexión a un host te pide confirmar su nombre. Puedes reanudar las transferencias
  interrumpidas. Corta pide confirmación antes de sobrescribir un archivo. La descarga de una carpeta se detiene si un nombre entra en
  conflicto con un archivo provisional `.corta-part`, conservando el archivo existente. Elige otro destino o resuelve ese
  archivo por separado; sobrescribir toda la carpeta no puede absorber un archivo parcial.
- **En el explorador**, como en el Finder: ⌘[ y ⌘] van atrás y adelante, ⌘↑ a la carpeta superior, ⌘R actualiza, ⇧⌘G (o
  un clic en la ruta) permite escribir una ruta, ⇧⌘N crea una carpeta y ⇧⌘. muestra los archivos ocultos. Haz clic en el
  título de una columna para ordenar. Haz clic derecho en una fila para ver sus acciones; doble clic en una carpeta para
  abrirla. Suelta archivos desde el Finder sobre la lista — o sobre una fila de carpeta — para subirlos; mientras arrastras, la lista (o la fila) se enmarca e indica adónde irán. Arrastra un archivo al Finder para descargarlo. Las transferencias están bajo el botón de flechas de la barra de herramientas, con
  la velocidad, el tiempo restante y Mostrar en el Finder.
  Con ⌘F puedes filtrar los nombres de todo el directorio SFTP cargado. Tras la transferencia puedes revisar los archivos omitidos.
  Pulsa Esc en el filtro para volver a la página anterior sin consultar al servidor. Seleccionar todo solo abarca la página actual. Al transferir carpetas verás cuántos archivos se transfirieron, cuántos ya existían y cuántos se omitieron, con ejemplos de los motivos.
- **Editar un archivo remoto.** **Editar** en el explorador — o un ⌘-clic en un `path:line` de un panel remoto — descarga
  una copia y la abre en tu editor. Configura primero **Ajustes ▸ Terminal ▸ Abrir archivo con**, con la ruta absoluta de
  un ejecutable de editor y los marcadores `{file}`, `{line}`, `{column}`
  ([ejemplos](../../CONFIGURATION.md#following-a-file-reference)). Subir tus cambios es un paso aparte y explícito, y Corta
  comprueba antes si el archivo remoto cambió mientras tanto. Los archivos de más de 64 MiB no se copian de esta forma;
  descárgalos desde el explorador, que muestra el progreso y permite cancelar. Una copia que nadie ha abierto ni
  modificado en 30 días se elimina la siguiente vez que se usa la edición remota; una con cambios que no has subido ni
  descartado se conserva.
- **Nombres.** Un nombre remoto con caracteres de control, de derecha a izquierda o de ancho cero los muestra como `�`, y
  una descarga los guarda como `_`, para que un nombre no pueda hacerse pasar por otro.

Cuando el servidor pide una contraseña, una frase de contraseña de clave o un código de un solo uso, o cuando un host es
nuevo y su clave necesita tu decisión, el explorador pregunta en un cuadro de diálogo sobre su ventana y entrega tu
respuesta a OpenSSH; no se guarda nada, así que al reconectar vuelve a preguntar. En el cuadro de la contraseña,
**Cancelar conexión** solo detiene el intento de conexión de esa ventana y te devuelve al campo del host.
Las demás ventanas mantienen sus propios diálogos de autenticación aunque se estén conectando al mismo host.
Si se te pide la frase de contraseña de una clave, **Cancelar** solo omite esa clave y ssh prueba el siguiente método de inicio de sesión. El cuadro
de diálogo de la clave del host muestra la huella y tiene Cancelar como opción predeterminada. Una clave en `ssh-agent`
o en el llavero, o una conexión `ControlMaster` existente desde tu terminal, inicia sesión sin preguntar.

Una conexión que falla dice por qué en una frase — contraseña o clave no aceptada, host que no responde, clave del host
desconocida o cambiada, servidor sin SFTP —, con las palabras de ssh en **Detalles**, y ofrece **Reintentar** o
**Editar conexión**.

Las subidas de la edición remota comparan el contenido remoto además del tamaño y la fecha de modificación, y envían la
instantánea privada que aprobaste. Si guardas otra edición local después del aviso de aprobación, Corta pide una nueva
decisión; los guardados durante una subida quedan pendientes. Tras un fallo de conexión, la siguiente edición o subida
vuelve a conectar, y una subida fallida conserva su decisión pendiente. Una vez conectada,
una operación que no ha terminado tras 120 segundos se detiene y la subida se ofrece de nuevo: una conexión atascada no
retiene una edición para siempre. Conserva las ediciones locales sin decidir antes
de eliminar los datos de la app. Consulta la [política de datos en reposo](../../SECURITY.md#5-data-at-rest) (en inglés).

**Conexión bloqueada.** Tras perder la red, `ssh` puede seguir ejecutándose y la reconexión normal no está disponible. **Forzar cierre y reconectar al host…**, en el menú y la paleta de comandos, pide confirmación, termina la conexión y ejecuta el mismo comando otra vez. Las tareas remotas pueden detenerse y se borra la salida del panel.

Con `ProxyJump` o `ProxyCommand`, la pregunta puede venir de un host intermedio. El título del diálogo lo indica y el consejo sobre la clave aclara que la huella no pertenece al destino. Comprueba quién pregunta antes de introducir la contraseña del destino. Cada paso de conexión dispone de 30 segundos, sin contar el tiempo con un diálogo de autenticación abierto. Después se puede reintentar.

Puedes cancelar una transferencia incluso mientras se comprueba el destino. Si cancelas una transferencia
que habías reanudado, se conserva el archivo parcial (`.corta-part`). Al pulsar **Reintentar** en esa fila,
Corta compara los bytes guardados con el inicio del archivo de origen antes de añadir datos. La comparación
puede llevar tiempo si el archivo es grande. Para reanudar una subida, Corta puede necesitar leer el archivo
parcial del servidor. Si los contenidos difieren, el archivo parcial queda intacto. Vuelve a iniciar la
transferencia y elige **Conservar ambos** para guardar el archivo con otro nombre o **Sobrescribir** para
sustituir el archivo parcial y empezar de cero.

Si al subir un archivo fallan tanto la sustitución del archivo de destino como la restauración del anterior,
comprueba en el mensaje de error las rutas del archivo anterior (`.corta-old-…`) y del nuevo (`.corta-part`).
Haz una copia de seguridad de cada uno antes de volver a intentarlo. No borres ni sobrescribas ninguno de los dos.

Si el disco local no responde en cinco segundos, esa fila falla y permite reintentar, mientras la ventana sigue respondiendo. Si una nueva descarga falla, se muestra el error y vuelve a ofrecerse la decisión sobre el conflicto, conservando la copia local. Una edición guardada durante la descarga se conserva y solicita una nueva aprobación.

<a id="images-in-the-terminal"></a>

## Imágenes en el terminal

Los programas que hablan el **protocolo de gráficos de kitty** pueden mostrar imágenes en línea:

```sh
kitten icat --transfer-mode=stream picture.png
```

Las imágenes se desplazan con el texto, se quedan en el historial y se eliminan con Borrar pantalla o Borrar historial
junto con el texto que las rodea. Dentro de la región de desplazamiento de un programa — el panel de un programa de
pantalla completa, por ejemplo —, una imagen se mueve con el texto de la región y se recorta donde sale por su borde. Una
imagen puede medir hasta 8192 píxeles por lado y 16 millones de píxeles en total. Otras herramientas compatibles con el
protocolo, como `timg` o `chafa`, también pueden usarlo, siempre que envíen la imagen en sí: Corta se niega por diseño a
leer una ruta de archivo que nombre un programa, y la animación no es compatible. Una imagen mayor que el panel se escala
para que quepa.

<a id="simulators"></a>

<a id="simuladores"></a>

## Crear un dispositivo y buscar apps

**Comprueba el destino.** Cada ventana tiene su propia selección. Cambiar de dispositivo no interrumpe el arranque en curso. Arrastra una `.app` para simulador o un `.apk` de Android a la vista previa correspondiente. Corta instala la app e intenta abrirla. Antes de desinstalar, comprueba el nombre, identificador y dispositivo. También se borran los datos de la app.

En el **Inspector** puedes probar la apariencia, el tamaño del texto o una ubicación simulada. Espera a que termine la operación y verifica el resultado en el dispositivo. Si falla, puedes reintentarla.

Para crear un iPad, el Xcode seleccionado debe ofrecer un entorno de ejecución de iOS instalado y un modelo de iPad compatible.

En el menú Visualización, elige **Mostrar u ocultar la barra de simuladores**. Selecciona un dispositivo o pulsa **Nuevo simulador**. En Android, comprueba el nivel de API, la arquitectura y la variante de la imagen.

Abre **Apps instaladas** con el dispositivo en marcha y escribe parte del nombre o identificador. Al borrar la búsqueda, el campo conserva el foco. Tras instalar una app, elige **Actualizar la lista de apps**.

<a id="the-command-palette"></a>

## La paleta de comandos

⇧⌘P abre la paleta de comandos: todos los comandos de Corta, buscables por nombre, con su atajo al lado. Escribe unas
letras y pulsa Retorno. Las letras coinciden en orden, no necesariamente juntas (`spr` encuentra Split Pane Right); el
nombre de un grupo (`panes`) o el nombre de configuración de un comando (`new-tab`) también lo encuentran. Los comandos
que ejecutaste hace poco aparecen primero. Hacer clic en otra ventana cierra la paleta y deja esa ventana delante. Es la
forma más rápida de llegar a los comandos que no tienen atajo predeterminado.

Los encabezados agrupan los resultados. Al cambiar la selección con las flechas, Corta pide a VoiceOver que anuncie el nuevo resultado y su atajo, si lo tiene. El foco permanece en el campo de búsqueda.

<a id="macos-integration"></a>

## Integración con macOS

- **Atajos.** Dos acciones: **Abrir ventana de Corta** (opcionalmente en una carpeta) y **Traer ventana de Corta al frente**.
  Ninguna ejecuta un comando en un shell.
- **Servicios.** El texto seleccionado del terminal se ofrece al menú **Servicios**.
- **Entrada de teclado segura.** **Shell ▸ Entrada de teclado segura** impide que otras aplicaciones lean tus pulsaciones
  mientras Corta está delante — para escribir contraseñas. Un candado en la barra de título indica cuándo está realmente activa.
- **VoiceOver** lee el texto del terminal y sigue al panel activo.
- **Portapapeles desde programas.** Desactivado por defecto. Con `allow-clipboard-write = true`, un programa — incluido uno
  dentro de `tmux` o a través de `ssh` — puede poner texto en tu portapapeles (OSC 52). Nada puede leerlo de vuelta.

<a id="speed-and-battery"></a>

## Velocidad y batería

Corta hace por su cuenta lo que es rápido; nada aquí necesita un ajuste. Esto es lo que hace, para que sepas qué esperar.

- **Al escribir, Corta solicita la frecuencia de actualización máxima de la pantalla.** Mientras escribes, pegas o compones con un
  método de entrada, Corta pide la frecuencia de fotogramas máxima de la pantalla — 120 Hz en una pantalla ProMotion — y
  la deja bajar un segundo después de la última tecla. El modo de bajo consumo, una ventana inactiva y la presión térmica
  vuelven a bajar el techo cuando no escribes; la presión térmica crítica siempre lo hace.
- **La pantalla completa con un solo panel puede reducir la latencia en macOS 27 o posterior.** Corta presenta entonces
  sus fotogramas directamente en la pantalla, saltándose el compositor del servidor de ventanas: alrededor de un fotograma
  menos de la tecla a la pantalla en el Mac medido. Una división, la barra de búsqueda o cualquier otra cosa dibujada sobre
  el texto hace volver al compositor mientras se muestra. En macOS 26, todas las ventanas usan la ruta de copia por cola
  clásica como medida de compatibilidad ante un fallo de WindowServer (#380); las cifras de latencia anteriores no se
  midieron en ese sistema. (`CORTA_DIRECT_FULLSCREEN=0` en el entorno de arranque desactiva los cambios de pantalla
  completa, pero no la ruta de compatibilidad de macOS 26.)
- **Lectura y visualización tienen ritmos propios.** El lector del PTY sigue analizando y la pantalla presenta el último estado a su ritmo. [Performance §5.33](../../PERFORMANCE.md#533-terminal-v2-measurements) separa las mediciones de V2 de análisis, entrada PTY y renderizado.
- **El desplazamiento y los programas de pantalla completa solo redibujan lo que cambió.** vim, less, tmux y una línea de
  estado se desplazan moviendo lo ya dibujado.
- **El historial se comprime en memoria.** Con 100 000 líneas al pasar de 120 a 140 columnas, la mediana de memoria física del proceso de prueba cinco segundos después de volver a comprimir el historial bajó de 277,0 a 10,7 MiB. El uso depende del texto y del tamaño de la ventana.
- **En reposo significa en reposo.** Un cursor parpadeante lo anima macOS en lugar de redibujarlo Corta, un shell en
  reposo no provoca despertares periódicos, y una ventana tapada o minimizada deja de dibujar por completo.
- **Los paneles ocultos ceden el paso.** Dos segundos después de que un panel quede oculto — otra pestaña, una ventana
  minimizada —, su salida se lee con prioridad de segundo plano, para que no compita con lo que estás mirando. No se
  pierde nada, y escribir o pegar en él restaura al momento la prioridad completa.

[Performance](../../PERFORMANCE.md) (en inglés) tiene las mediciones y cómo se hicieron.

<a id="settings-and-the-config-file"></a>

## Ajustes y archivo de configuración

En Ajustes busca una clave, un atajo o una etiqueta en inglés o chino simplificado. Elige un resultado para ir al control. Al igual que `dangerous`, la opción anterior `paste-warning = always` avisa al pegar varias líneas o texto de riesgo.

Todos los ajustes están en un único archivo de texto, `~/.config/corta/config`. **Corta ▸ Ajustes…** (⌘,) edita ese mismo
archivo, y editarlo a mano está igual de soportado:

Los Ajustes son una barra lateral de categorías, con la misma disposición que Ajustes del Sistema:

- **General** ([Idioma de la app](#language) · `app-language`) — el tamaño de las ventanas nuevas, restaurar ventanas, confirmar el cierre, las notificaciones de tareas
  largas y las actualizaciones.
- **Apariencia** — modo claro u oscuro, tipo y tamaño de letra, vista previa, forma y parpadeo del cursor, barra de estado inferior y detalles del host.
- **Temas** — temas de cada modo y editor gráfico.
- **Terminal** — historial de desplazamiento y comandos, ancho de caracteres, campana, búsqueda, sugerencias y marcas, apertura de archivos e integración del shell.
- **Teclado y ratón** — Usar Opción como Meta, cómo se abren los enlaces, el modificador que selecciona texto mientras un
  programa controla el ratón, copiar al seleccionar, y los modos y colores del indicador de fuente de entrada.
- **Atajos** — la tecla de cada comando; aparece una flecha de restablecer junto a los que has cambiado.
- **Conexiones** — Conectar con un host y los preajustes guardados.
- **Espacios de trabajo** — disposiciones guardadas y proyectos remotos.
- **Simuladores** — perfil de recursos de Android, límites de permisos de la CLI e instrucciones opcionales para agentes.
- **Privacidad y seguridad** — la escritura en el portapapeles desde programas (OSC 52), la Entrada de teclado segura, el
  historial de directorios y los hosts recientes.

Estos controles editan el mismo archivo de configuración. Los colores de los temas personalizados se pueden editar de
forma gráfica o mediante el archivo.

El botón de globo de la barra de herramientas de la ventana conecta con un host, para un terminal o para sus archivos: una
hoja en la ventana con el host — puede ser un alias de la configuración — y el usuario, el puerto y la clave privada en
**Avanzado**; sugiere hosts recientes y configurados, y un usuario, puerto o clave vacíos respetan la configuración de
OpenSSH. Desde un panel remoto ofrece primero los archivos de ese host ([Trabajo remoto](#remote-work-ssh-and-sftp)).

```ini
theme = corta
appearance = auto
font-size = 14
scrollback-lines = 20000
notify-on-long-task = true
bind.equalize-panes = ctrl+cmd+e
```

La mayoría de los ajustes se aplican al instante; unos pocos (tamaño de ventana, longitud del historial) se aplican a la
siguiente ventana o sesión. [Configuration](../../CONFIGURATION.md) (en inglés) enumera cada clave, su valor predeterminado y
cuándo surte efecto.

<a id="keyboard-shortcuts"></a>

## Atajos de teclado

Cambia cualquier atajo con `bind.<command>` en el archivo de configuración; un valor vacío lo elimina, y entonces la
pulsación llega al programa del terminal:

```ini
bind.equalize-panes = ctrl+cmd+e
bind.close =
```

Con `sequence.split-right = ctrl+cmd+k > r`, pulsa en la terminal ⌃⌘K y después R en 1,25 segundos. Esc cancela. La primera combinación debe estar libre e incluir ⌘. ⌘D sigue funcionando. La composición de texto y el modo de copia con teclado tienen prioridad.

**Ayuda ▸ Atajos de teclado** muestra los que están en vigor en columnas alineadas; los comandos sin asignación aparecen
como **Sin configurar**. El menú contextual del terminal muestra los mismos atajos configurados.

El menú **Shell** mantiene a mano dividir, reabrir y Borrar pantalla. Las demás herramientas están agrupadas en
**Mover el foco**, **Comandos y salida**, **Directorio de trabajo**, **Distribución de paneles** y **Terminal y conexión**.

Los valores predeterminados, a fecha de esta versión — [Keyboard shortcuts](../../CONFIGURATION.md#5-keyboard-shortcuts)
(en inglés) es la lista de referencia:

| Comando | Atajo |
| --- | --- |
| Nueva ventana / Nueva pestaña | ⌘N / ⌘T |
| Nueva ventana privada | ⇧⌘N |
| Salto rápido… | ⇧⌘J |
| Ir al siguiente panel en espera | ⌥⌘J |
| Cerrar | ⌘W |
| Dividir panel a la derecha / hacia abajo | ⌘D / ⇧⌘D |
| Mover el foco | ⌥⌘ + flecha |
| Redimensionar panel | ⌃⌘ + flecha |
| Ampliar panel | ⇧⌘↩ |
| Reabrir el panel cerrado | ⇧⌘T |
| Aumentar / Reducir / Tamaño real | ⌘= / ⌘− / ⌘0 |
| Buscar… / Buscar siguiente / Buscar anterior | ⌘F / ⌘G / ⇧⌘G (Buscar siguiente y anterior son fijos) |
| Copiar / Pegar / Seleccionar todo | ⌘C / ⌘V / ⌘A |
| Desplazar una página / al principio o al final | ⇧RePág, ⇧AvPág / ⇧Inicio, ⇧Fin |
| Comando anterior / siguiente | ⌘↑ / ⌘↓ |
| Comando fallido anterior / siguiente | ⇧⌘↑ / ⇧⌘↓ |
| Exportar texto… | ⇧⌘S |
| Borrar pantalla | ⌘K |
| Ajustes… | ⌘, |
| Cambiar de espacio de trabajo… | ⌥⌘P |
| Volver al espacio de trabajo anterior | ⌥⌘B |
| Paleta de comandos… | ⇧⌘P |

Todos los demás comandos — Igualar paneles, Borrar historial, Restablecer terminal, Explorar archivos remotos…, los
comandos de salida y de directorio de trabajo — no tienen tecla predeterminada y están a una búsqueda en la paleta de
comandos. [Keyboard shortcuts](../../CONFIGURATION.md#5-keyboard-shortcuts) (en inglés) tiene la tabla completa con el nombre
`bind.` de cada comando.

<a id="when-something-goes-wrong"></a>

## Cuando algo va mal

La [Solución de problemas](TROUBLESHOOTING.md) cubre lo que ves cuando algo falla y cómo arreglarlo — una descarga que
macOS no abre, una fuente rechazada, un atajo que no hace nada. [Features and limitations](../../FEATURES.md) (en inglés)
enumera lo que Corta todavía no hace. Informa de cualquier otra cosa en
[GitHub Issues](https://github.com/noah-qin/Corta/issues/new/choose). Para preguntas de uso, ve a
[Discussions → Q&A](https://github.com/noah-qin/Corta/discussions/categories/q-a) o pregunta en `#help` en el
[Discord](https://discord.gg/QNdWfdwr7j).

<a id="coding-agent-state-and-program-notifications"></a>

## Estado de los agentes de código y notificaciones de programas

En el menú Shell, envía la selección o la salida del último comando al panel del agente. «Body only» quita la cabecera de origen que se añade por defecto. Las rutas del texto se conservan. Pulsa Retorno para añadir el texto al borrador y ⌘Retorno para pegarlo en la entrada del agente. Confirma el envío en el agente.

Si cancelas el pegado o la cola lo rechaza, vuelve a abrir el campo de redacción en el mismo panel. Si ya hay otro borrador, añade el texto pendiente al final y revísalo antes de volver a pulsar ⌘Retorno.

**Hoy Claude Code es la única herramienta de línea de comandos con una integración dedicada del estado de las tareas.** Se
desarrolló y validó con **Claude Code 2.1.310** instalado en macOS arm64; no es una garantía de compatibilidad para todas
las versiones de Claude. Codex, Gemini CLI, pi, Kimi, Grok Build, Qwen Code, OpenCode y Aider no tienen un adaptador dedicado
en Corta. Los protocolos genéricos de notificación y progreso están disponibles para cualquier programa; la detección de
procesos no es una integración completa de agentes. Consulta el
[alcance de compatibilidad y los límites de la verificación](../../CONFORMANCE.md#cli-signal-compatibility) (inglés).
En las pruebas, Codex 0.166.0 comunicó su estado mediante el analizador genérico.

Por defecto, los paneles de agentes distinguen en su pestaña Trabajando (color de acento), Esperando tu respuesta
(naranja), Completado (verde), Error (rojo), Inactivo (gris) y Estado desconocido (un punto gris hueco). Inactivo significa que
no se informa de ningún turno activo, incluso antes de empezar o después de parar; solo un `done` explícito significa que ha
terminado. Un anillo de progreso sigue los informes OSC 7501 u OSC 9;4. El Dock cuenta los paneles en espera y muestra el
progreso total. Abre la paleta de comandos o **Ventana → Agentes** para encontrar cada panel de agente en todas las ventanas;
al elegir una entrada se enfoca. En la paleta, los agentes aparecen primero al explorar y después de los comandos que coinciden
al buscar, y Retorno sigue ejecutando el comando resaltado: muévete con las flechas hasta un agente para saltar a él. Varios
agentes en un panel se muestran con su estado más urgente. El estado y el nombre de la aplicación los declara el programa; no
son identidades verificadas. Los metadatos genéricos OSC 21337 pueden añadir al estado actual un color indicador y una
etiqueta cuando el título de la tarea está vacío. Sin estado de tarea, la etiqueta sigue siendo Estado desconocido.
`status-color` solo se guarda como metadato; el texto de pestañas y menús nativos usa el color del sistema. Claude Code
2.1.310 no activa este canal de metadatos.

La consulta de estado OSC 7501 de Claude Code no necesita ningún ajuste en una sesión interactiva normal. Requiere Claude Code
2.1.295 o posterior; la referencia comprobada por Corta es 2.1.310, no todo ese rango de versiones. El estado no atraviesa tmux
activando `allow-passthrough`: Claude examina tmux por su cuenta. Las sesiones en segundo plano de Claude no informan
OSC 7501 aunque estén conectadas; esto difiere de un panel oculto de Corta con una sesión interactiva. Quita
`CLAUDE_CODE_DISABLE_TERMINAL_TITLE` para permitir la consulta y los informes. Consulta los
[requisitos de terminal de Anthropic](https://code.claude.com/docs/en/terminal-config#see-session-status-in-your-terminal).
Cuando un panel oculto de Corta pide permiso, hace una pregunta o necesita iniciar sesión, Corta publica un mensaje fijo.
Para el texto propio de Claude Code, pon su `preferredNotifChannel` en `ghostty` (OSC 777), `iterm2` (OSC 9) o `kitty`
(OSC 99) en el `settings.json` de Claude o en `/config` → Local notifications. `auto` no elige un canal de mensajes para
Corta. `terminal_bell` envía BEL, `iterm2_with_bell` añade BEL a OSC 9, y `notifications_disabled` desactiva el canal de
notificaciones de Claude, pero no los avisos 7501 de Corta. Corta se sigue identificando como Corta. Estos detalles propios de
Claude se basan en la versión de referencia comprobada; su disponibilidad depende de la versión instalada. Los avisos de
permiso explícitos de Claude suelen esperar unos seis segundos sin escribir; los recordatorios de finalización suelen esperar
unos 60 segundos y requieren que no haya ningún agente en segundo plano en marcha. Son independientes de los informes de
estado inmediatos. Consulta el [momento de las notificaciones](https://code.claude.com/docs/en/hooks#notification). Que Corta
entienda OSC 9;4 no significa que Claude envíe progreso en Corta: el canal de progreso de 2.1.310 requiere
`terminalProgressBarEnabled` y un terminal que reconozca como compatible; la identidad normal de Corta no se elige.

Los programas sin soporte de estado se detectan por el nombre del proceso en primer plano (claude, claude-code, codex,
gemini, aider, opencode); añade nombres con `agent-processes = my-agent,another-agent`. Estos paneles muestran Estado
desconocido mientras el proceso está activo: la salida y el redibujado del indicador no prueban que una tarea avance. Volver
al shell o una salida limpia del proceso significa Inactivo, no Completado; una salida con fallo conocida significa Error.
Las notificaciones y BEL piden atención sin cambiar el estado de la tarea. El silencio por sí solo no significa que haya
terminado. El ajuste existente de BEL (sonoro / visual / silencio) no cambia. Un límite de comando del shell informado
también termina un estado y un progreso obsoletos cuando una herramienta caída no puede borrarlos. El estado de salida 130
(o una sesión lanzada directamente que termina por SIGINT) significa interrumpido / Inactivo, no Completado; otras salidas
distintas de cero conocidas significan Error. Un nuevo comando informado borra el resumen anterior. Sin un límite del shell
ni el fin de la sesión, Corta no puede detectar un fallo silencioso solo a partir de la salida.

`agent-status = false` oculta los indicadores de estado y la lista. `notify-from-programs = false` desactiva los avisos de
programas y de atención de agentes. Los mensajes de programas se muestran como mensajes del panel bajo el nombre del panel en
Corta, limitados y depurados, y agrupados en como mucho una entrega cada cinco segundos por panel. Mientras un panel sigue en
un estado bloqueado informado, un aviso de programa retrasado no vuelve a alertar de una espera ya anunciada. Un aviso que
llega antes de la primera entrega puede aportar su mensaje en su lugar. Se necesita el permiso de notificaciones de macOS;
activa **Globo en el icono de la app** en los ajustes de notificaciones de la app para el recuento del Dock. El Centro de
notificaciones puede conservar el texto y mostrarlo en la pantalla bloqueada. Hacer clic enfoca el panel; cerrar o reiniciar
el panel cancela los avisos de programa pendientes. Salir de un episodio bloqueado cancela su aviso de atención fijo, mientras
que los mensajes independientes de programas mantienen su propia vida. BEL no puede sustituir un texto de programa pendiente
ni volver a alertar de una espera anunciada. La visibilidad se comprueba de nuevo antes del envío; la entrega posterior la
controla macOS.

<a id="programs-using-osc-extensions"></a>

## Programas que usan extensiones OSC

Usa `imgcat picture.png` de iTerm2 (o un GIF animado) para mostrar una imagen en línea; los GIF muestran su primer
fotograma. Se aceptan tamaños en celdas, píxeles, porcentaje y automáticos, y por defecto se conserva la proporción. Las
imágenes se desplazan con el texto; Borrar historial elimina las que están en el historial. Las descargas de archivos se
rechazan.

La integración del shell de VS Code usa los mismos registros de indicador y de comandos que los hooks de Corta. Los
informes de host y directorio de iTerm2 son solo informativos para hosts remotos. Los programas de kitty pueden fijar colores
y formas del puntero; al pasar sobre un enlace se sigue viendo una mano. Las escrituras en el portapapeles con OSC 52,
iTerm2 Copy o el subconjunto de solo texto de OSC 5522 de kitty requieren `allow-clipboard-write = true`; las lecturas se
rechazan siempre.

`printf '\e]1337;RequestAttention=once\a'` hace rebotar el icono del Dock cuando Corta no está activo. `yes` sigue pidiendo
atención hasta que se active, `no` lo cancela y `fireworks` se comporta como `once`. Los programas no pueden traer la ventana
al frente. La [tabla de veredictos OSC](../../CONFORMANCE.md#osc-verdict-table) (inglés) registra cada familia admitida,
ignorada y rechazada.
