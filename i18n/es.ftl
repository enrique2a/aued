# Español. Mismas claves y variables que en.ftl.
# Sintaxis: ver README.md en esta carpeta.

## Pantalla de ayuda (F10 / Ctrl+H)

help-text =
    Ctrl+S          Guardar (sin nombre: elige carpeta y escribe un nombre)
    Alt+S           Guardar cifrado: el nombre lleva .age; 1 = mi clave,
                    2 = una contraseña (también cambia de una a otra)
    Alt+K           Clave de cifrado: 1 = respaldar (con contraseña),
                    2 = restaurar, 3 = dónde está (copia la ruta)
    Alt+P           Copiar ruta: 1 = la ruta completa del archivo,
                    2 = su carpeta
    Ctrl+O          Abrir archivo: navega con flechas, Enter abre, Retroceso
                    sube, escribir filtra (pregunta si hay cambios sin guardar)
    Ctrl+Z          Deshacer (una palabra a la vez al escribir)
    Ctrl+Y          Rehacer
    Ctrl+Q          Salir. Con cambios sin guardar pregunta: S (o Y) guarda
                    antes, D los descarta, Esc cancela; Ctrl+O pregunta igual
    Ctrl+G          Ir a la línea
    Flechas         Mover el cursor (↑/↓ por fila en pantalla, mantiene la columna)
    RePág / AvPág   Subir / bajar una pantalla
    Inicio / Fin    Inicio / fin de la línea
    Ctrl+Inicio/Fin Inicio / fin del documento
    Ctrl+Mayús+     Seleccionar desde el cursor hasta el inicio / fin del
    Inicio / Fin    documento; sin esas teclas, Ctrl+K y luego
                    Ctrl+Inicio o Ctrl+Fin
    Ctrl+← / →      Palabra anterior / siguiente (también Alt+B / Alt+F)
    Alt+M           Mitad de la línea
    F8 / Ctrl+K     Marcar inicio / quitar la marca
    Ctrl+B          Selección por columnas (también Alt+Mayús+flechas):
                    las flechas la amplían; escribir, Ctrl+V, Retroceso
                    y Supr actúan en cada línea; Ctrl+C copia, Esc la
                    termina
    Ctrl+C          Copiar de la marca al cursor (sin marca: la palabra)
    Ctrl+V          Pegar
    Codificaciones  Un archivo en Windows-1252 o UTF-16 se abre y se guarda de nuevo así (se ve en la barra de estado); si no puede contener un carácter, al guardar pregunta si guardarlo como UTF-8
    Ctrl+X          Cortar de la marca al cursor
    Retroceso/Supr  Borrar la selección (sin ella: un carácter)
    Alt+W           Copiar la palabra actual o la siguiente
    Alt+L           Copiar la línea actual
    Alt+↑ / ↓       Copiar la línea anterior / siguiente
    Ctrl+D          Duplicar la línea (o las seleccionadas)
    Ctrl+E          Eliminar la línea (o las seleccionadas)
    Ctrl+F          Buscar (resalta coincidencias, ignora mayúsculas y acentos)
    Ctrl+R          Buscar y reemplazar (Tab cambia de campo, Enter reemplaza
                    y avanza, Ctrl+A reemplaza todo en un solo paso de deshacer)
    Ctrl+L          Activar o quitar el modo de solo lectura
    F10 / Ctrl+H    Esta ayuda

    Ratón           Clic mueve el cursor, arrastrar selecciona, doble clic
                    selecciona una palabra, la rueda desplaza. En el navegador
                    de archivos, clic selecciona y un segundo clic abre. Mantén
                    Mayús para la selección propia de la terminal, o inicia
                    con --no-mouse.

    Esc para cerrar esta ayuda
help-close-hint = ↑↓ RePág/AvPág desplazar  Tab idioma  Esc cerrar
help-language = Idioma: { $name } — Tab para cambiar
language-save-failed = Idioma cambiado, pero no se pudo guardar: { $error }
settings-no-folder = no hay carpeta de ajustes (HOME no está definido)

## Barra de estado

status-untitled = [Sin nombre]
status-read-only-tag = [SOLO LECTURA]
status-encrypted-tag = [CIFRADO]
status-encoding-tag = [{ $encoding }]
status-help-hint = F10/Ctrl+H ayuda
status-mark = -- MARCA --  Ctrl+C copiar  F8/Ctrl+K quitar
status-block = -- COLUMNAS --  escribe en cada línea  Ctrl+C copiar  Esc quitar

## Preguntas. En español, s o y responden «sí».

confirm-quit = Cambios sin guardar. ¿Guardar antes de salir? S guardar, D descartar, Esc cancelar
confirm-discard = Cambios sin guardar. ¿Guardar antes de abrir? S guardar, D descartar, Esc cancelar
tab-new = Pestaña nueva (Ctrl+T)
tab-open = Abrir… (Ctrl+O)
tab-save = Guardar (Ctrl+S)
tab-undo = Deshacer (Ctrl+Z)
tab-redo = Rehacer (Ctrl+Y)
tab-close = Cerrar pestaña (Ctrl+W)
confirm-overwrite = { $file } ya existe. ¿Reemplazarlo? (s/n)
save-utf8-question = Este archivo se guarda como { $encoding }, que no puede contener “{ $char }”. ¿Guardarlo como UTF-8? Los demás programas lo leerán entonces como UTF-8.
save-utf8-question-console = { $encoding } no puede contener “{ $char }”. ¿Guardar el archivo como UTF-8? (s/n)
button-yes = Sí
button-no = No
button-cancel = Cancelar
button-discard = Descartar
button-save = Guardar
save-changes-title = { $file } tiene cambios sin guardar
save-changes-question = ¿Quiere guardarlos antes de cerrar?

## Indicaciones y barra de búsqueda

goto-prompt = Ir a la línea:
find-label = Buscar:
replace-label = Reemplazar:
find-no-matches = Sin coincidencias
find-hint = [Enter siguiente, Esc cancelar]
replace-hint = [Tab cambiar, Enter reemplazar+siguiente, Ctrl+A todo, Esc cancelar]
replace-none = No hay coincidencias para reemplazar
replaced-count = Reemplazos: { $count }
find-previous = Coincidencia anterior (Mayús+Enter)
find-next = Coincidencia siguiente (Enter)
replace-one = Reemplazar
replace-all = Reemplazar todo (Ctrl+A)
tab-search-label = Buscar en todas las pestañas
tab-search-find = Buscar (Enter)
tab-search-summary = Coincidencias: { $count } · Pestañas: { $tabs } de { $total }
tab-search-summary-more = Las primeras { $count } coincidencias · Pestañas: { $tabs } de { $total }
find-all-tabs = Todas las pestañas
goto-range = Línea 1 a { $last }
goto-tab-prompt = Ir a la pestaña:
goto-tab-range = Pestaña 1 a { $last }

## Archivos

saved = Guardado
saved-as = Guardado como { $file }
save-failed = No se pudo guardar: { $error }
not-saved = No se guardó
opened = Abierto { $file }
new-file = Archivo nuevo { $file }
kept-current-file = Se mantiene el archivo actual
is-folder = { $name } es una carpeta
open-not-text = No se puede abrir { $file }: no es un archivo de texto (tiene datos binarios)
crypt-no-key = no hay una clave en { $path }
crypt-no-key-place = no hay carpeta de configuración donde guardar una clave
crypt-wrong-key = se cifró con otra clave
crypt-bad-key = el archivo de clave { $path } no contiene una clave válida
crypt-damaged = el archivo cifrado está dañado
crypt-not-utf8 = el texto descifrado no es UTF-8
crypt-unsupported = esta versión de aued no puede abrir archivos cifrados
key-created = Guardado cifrado como { $file }. Nueva clave creada en { $path }: guarda una copia; sin ella no se puede abrir el archivo
crypt-needs-password = necesita su contraseña
crypt-wrong-password = contraseña incorrecta
encrypt-choice = Cifrar { $file } con: 1 = mi clave, 2 = una contraseña (Esc cancela)
password-open = Contraseña de { $file }:
password-new = Nueva contraseña para { $file } (si la pierdes, el archivo no se podrá abrir):
password-again = Escribe la misma contraseña otra vez:
password-empty = Primero escribe una contraseña.
password-mismatch = Las contraseñas no coinciden; empieza de nuevo.
password-wrong = Contraseña incorrecta; inténtalo de nuevo.
password-wrong-kept = Contraseña incorrecta. Escribe para reemplazarla, o Retroceso para corregir el final.
saved-with-password = Guardado { $file } cifrado con contraseña
saved-encrypted-plain-left = Guardado cifrado como { $file }; { $plain } sigue en el disco, sin cifrar
not-opened = No se abrió
encrypt-title = Cifrar { $file }
encrypt-how = Ábrelo después con tu clave (guardada en key.txt) o con una contraseña que escribas.
encrypt-with-key = Mi clave
encrypt-with-password = Una contraseña
password-title-new = Nueva contraseña para { $file }
password-title-open = Contraseña de { $file }
password-label = Contraseña
password-label-again = La misma contraseña otra vez
password-lost-warning = Si pierdes la contraseña, el archivo no se podrá abrir. Una larga (cinco o seis palabras) es lo más seguro.
password-no-match = Las contraseñas no coinciden
password-show = Mostrar contraseña
password-hide = Ocultar contraseña
password-strong = Fuerte
password-fair = Aceptable
password-weak-short = Débil: muy corta (10 caracteres o más)
password-weak-common = Débil: una de las contraseñas más usadas
password-weak-predictable = Débil: demasiadas repeticiones o secuencias
password-weak-simple = Débil: hazla más larga o mezcla tipos de caracteres
password-weak-ask = Esta contraseña es débil y podría adivinarse probando muchas. ¿Usarla de todos modos?
password-weak-ask-console = { $reason }. Podría adivinarse: ¿usarla de todos modos? (s/n)
open-failed = No se puede abrir { $file }: { $error }
picker-read-failed = No se pudo leer el documento: { $error }
picker-new-name = sin título.txt
opened-read-only = Se abrió { $file } solo para leer: la aplicación que lo envió no permite cambios. Guardar como… guarda una copia.
received-text = Texto recibido
other-session-title = aued ya está abierto en otra sesión
other-session-text = Está abierto en otra sesión o en otra pantalla, con sus pestañas y cambios sin guardar. Traer sus pestañas aquí lo cierra allá, conservando sus cambios, y las abre aquí.
other-session-bring = Traer sus pestañas aquí
other-session-another = Abrir otro aquí
other-session-closing = Cerrando aued en la otra sesión…
other-session-refused = El otro aued no pudo cerrarse: tiene cambios que no puede conservar. Ciérrelo allá.
other-session-no-answer = El otro aued no respondió. Ciérrelo allá, o abra otro aquí.
quit-request-refused = Otra sesión pidió cerrar aued, pero hay cambios aquí que no se pueden conservar. Guárdelos o ciérrelos, y vuelva a pedirlo.
menu-where = Línea { $line } · { $text }
menu-where-line = Línea { $line }

## Edición

read-only-hint = Solo lectura — Ctrl+L para desbloquear
read-only-on = Modo de solo lectura
read-only-off = Edición activada
nothing-to-undo = No hay nada que deshacer
nothing-to-redo = No hay nada que rehacer

## Copiar

nothing-marked = No hay nada marcado (pulsa F8/Ctrl+K para marcar)
copied = Copiado
copied-word = Palabra copiada
copied-word-is = Palabra copiada: { $word }
copied-line = Línea copiada
copied-previous-line = Línea anterior copiada
copied-next-line = Línea siguiente copiada
no-word = No hay palabra para copiar
no-previous-line = No hay línea anterior
no-next-line = No hay línea siguiente
copied-aued-only = { $label } solo en aued — instala wl-clipboard o xclip
copy-osc52-failed = { $label } (falló OSC 52: { $error })

## Navegador de archivos

browser-title-open = Abrir — { $dir }
browser-title-save = Guardar en — { $dir }
browser-title-save-encrypted = Guardar cifrado en — { $dir }
browser-hint-open = ↑↓ mover  Enter abrir  Retroceso subir  escribe para filtrar  Esc cancelar
browser-hint-save = Escribe un nombre  ↑↓ mover  Enter guardar/abrir carpeta  Retroceso subir  Esc cancelar
browser-new-file = Archivo nuevo: { $name }
browser-save-here = Guardar aquí como: { $name }
browser-go-to = Ir a: { $path }
browser-save-as = Guardar como: { $path }
browser-open-path = Abrir: { $path }
browser-empty = (carpeta vacía)
folder-open-failed = No se puede abrir la carpeta { $dir }: { $error }
no-such-folder = No existe la carpeta: { $path }

## Línea de comandos

cli-unknown-lang = idioma desconocido "{ $lang }" (usa en, es o zh-CN)
cli-missing-lang = --lang necesita un idioma: en, es o zh-CN

## App: ayuda (F10 / Ctrl+H) y menú. En help-text-app, cada línea es una
## entrada: las teclas, dos o más espacios y lo que hacen.

help-title = Ayuda
help-language-label = Idioma
help-text-app =
    Ctrl+T          Pestaña nueva
    Ctrl+O          Abrir un archivo en una pestaña: escribir filtra, Enter abre, Retroceso sube
    Ctrl+W          Cerrar la pestaña (pregunta si tiene cambios sin guardar)
    Ctrl+Tab        Pestaña siguiente (Ctrl+Mayús+Tab: anterior); arrastra una pestaña para moverla
    Ctrl+1…8        Ir a la pestaña 1 a 8 (Ctrl+9: la última); el menú del clic derecho en una pestaña también va a la primera, la última o una por número
    Ctrl+\          Una vista nueva a la derecha, hasta 5 columnas (en un teléfono: dividir en dos, otra vez para volver a una); Ver ▸ Dividir abajo apila hasta 3 en una columna y Quitar división junta todas las pestañas en una; cada vista tiene sus propias pestañas (un archivo en dos vistas es un solo documento, con un cursor en cada una; cerrarlo en una deja la otra); el menú de una pestaña (clic derecho) la abre en la vista siguiente; F6 / Mayús+F6 o un clic pasa a la vista siguiente o anterior, y las líneas entre ellas se arrastran para cambiar su tamaño; el menú de una pestaña la mueve (Mover a…) o la muestra también (Clonar en…) en otra vista (nombrada por su posición, como Vista izquierda) o en una nueva, y una pestaña arrastrada sobre otra vista se mueve allí
    Ctrl+S          Guardar (sin nombre: elige carpeta y escribe un nombre)
    Ctrl+Mayús+S    Guardar como
    Ctrl+Z          Deshacer (una palabra a la vez al escribir)
    Ctrl+Y          Rehacer
    Ctrl+G          Ir a la línea
    Ctrl++ / Ctrl+-  Agrandar / achicar el texto de esta pestaña (también Ctrl+=; Ctrl+0: vuelve al predeterminado; también Ctrl+rueda)
    Ctrl+F          Buscar (resalta coincidencias, ignora mayúsculas y acentos)
    Ctrl+Mayús+F    Buscar en todas las pestañas (también Buscar ▸ Buscar en todas las pestañas… y Todas las pestañas en la barra de búsqueda): el texto seleccionado, o escribir y Enter; las coincidencias se listan por archivo, un clic o ↑/↓ y Enter va a una, F4 / Mayús+F4 a la siguiente / anterior; Esc en la lista la cierra
    Ctrl+R          Buscar y reemplazar (Tab cambia de campo, Enter reemplaza y avanza, Ctrl+A reemplaza todo)
    Flechas         Mover el cursor (↑/↓ mantienen la columna)
    RePág / AvPág   Subir / bajar una pantalla
    Inicio / Fin    Inicio / fin de la línea
    Ctrl+Inicio/Fin  Inicio / fin del documento
    Ctrl+← / →      Palabra anterior / siguiente (también Alt+B / Alt+F)
    Alt+M           Mitad de la línea
    Alt+Z           Ajuste de línea sí o no (no: las líneas largas se desplazan de lado, con Mayús+rueda o el dedo)
    F8 / Ctrl+K     Marcar inicio / quitar la marca
    Ctrl+B          Selección por columnas (también Alt+Mayús+flechas, o Alt+arrastrar con el ratón): las flechas la amplían; escribir, Ctrl+V, Retroceso y Supr actúan en cada línea; Ctrl+C / Ctrl+X la copian o cortan; Esc la termina
    Ctrl+C          Copiar desde la marca (o la selección) hasta el cursor; sin ninguna, la palabra del cursor
    Ctrl+V          Pegar
    Codificaciones  Un archivo en Windows-1252 o UTF-16 se abre y se guarda de nuevo así (se ve en la barra de estado); Archivo ▸ Guardar como UTF-8 lo cambia, y al guardar pregunta antes si no puede contener un carácter
    Imágenes        Ctrl+V con una captura de pantalla en el portapapeles, o Editar ▸ Insertar imagen…: se guarda en una carpeta junto al archivo (notas.images para notas.txt) y se muestra bajo su línea ![](notas.images/…); en un archivo cifrado, se cifra igual (captura.png.age)
    Copiar imagen   Clic derecho en una imagen (o su línea), o Editar ▸ Copiar imagen: la imagen misma en el portapapeles, para pegarla en otros programas; Guardar imagen como… la escribe en un archivo propio; de un archivo cifrado, descifrada
    Exportar        Archivo ▸ Exportar como HTML…: un solo archivo con el texto y sus imágenes dentro, para compartir o guardar; ábrelo en un navegador, e Imprimir ▸ Guardar como PDF hace un PDF
    Ctrl+X          Cortar la selección (o desde la marca hasta el cursor)
    Ctrl+A          Seleccionar todo
    Ctrl+Mayús+Inicio / Fin  Seleccionar desde el cursor hasta el inicio / fin del documento (también en el menú Editar y en el del clic derecho)
    Alt+W           Copiar la palabra actual o la siguiente
    Alt+L           Copiar la línea actual
    Alt+↑ / ↓       Copiar la línea anterior / siguiente
    Ctrl+D          Duplicar la línea (o las seleccionadas) debajo
    Ctrl+E          Eliminar la línea (o las seleccionadas)
    Ctrl+L          Activar o quitar solo lectura en esta pestaña
    F10 / Ctrl+H    Esta ayuda
    Menú / Mayús+F10  El menú del clic derecho, en el cursor (Copiar palabra toma su palabra)
    Alt+P           Ruta: copiar la ruta completa del archivo o la de su carpeta, o abrir su carpeta (también en Archivo ▸ Ruta y en el menú del clic derecho de la pestaña)
    Ctrl+Q          Salir (pregunta si hay cambios sin guardar)
    F11             Pantalla completa sí o no; el menú Ventana también maximiza, agranda, achica o ajusta la ventana a la pantalla
    Menú Ver        Números de línea: mostrarlos u ocultarlos; Resaltar coincidencias de la selección: los otros lugares con el texto seleccionado (una línea, 2 caracteres o más, sin distinguir mayúsculas ni acentos) se marcan con un fondo suave y en la barra de desplazamiento; Sugerencias del teclado (teléfonos): el teclado sugiere y corrige palabras, revisa ortografía y gramática, y acepta voz; si se quita, no cambia lo que se escribe; Teclado al tocar (teléfonos): si se quita, tocar solo mueve el cursor y el teclado sale con ⌨ o una pulsación larga; Barra de teclas: Esc, Ctrl, Alt, Mayús, flechas y más sobre el teclado del teléfono (toca Ctrl, Alt o Mayús para la siguiente tecla, mantén pulsado para dejarla activa; ⌨ oculta o muestra el teclado); Panel de edición: botones para mover, seleccionar y editar con el dedo; Espacio para el teclado: sitio abajo para el teclado del teléfono en escritorio remoto; Diálogos de archivos del sistema (escritorio): Abrir y Guardar como usan los diálogos del sistema; desactivado, el explorador de archivos de la aplicación; Reabrir archivos al iniciar: los archivos de cada vista se vuelven a abrir en ella la próxima vez (desactivado, las vistas y sus tamaños vuelven igual)
    Ratón           Clic mueve el cursor, arrastrar selecciona, doble clic selecciona una palabra, la rueda desplaza; clic central cierra una pestaña; clic derecho (pulsación larga en pantallas táctiles) muestra Deshacer, Cortar, Copiar, Pegar…
context-show-keyboard = Mostrar teclado
context-hide-keyboard = Ocultar teclado
context-undo = Deshacer
context-redo = Rehacer
context-cut = Cortar
context-copy = Copiar
context-paste = Pegar
context-select-all = Seleccionar todo
context-select-word = Seleccionar palabra
context-select-line = Seleccionar línea
context-select-to-start = Seleccionar hasta el inicio
context-select-to-end = Seleccionar hasta el final
menu-insert-image = Insertar imagen…
dialog-image-title = Insertar imagen
image-added = Imagen agregada
image-not-a-file = Las imágenes necesitan el documento guardado como archivo en este dispositivo, para guardarlas en una carpeta junto a él.
image-save-first = Guarda primero el documento: sus imágenes van en una carpeta junto a él.
image-not-supported = { $file } no es una imagen PNG, JPEG, GIF, WebP ni BMP.
image-failed = No se pudo agregar la imagen: { $error }
context-copy-image = Copiar imagen
context-save-image = Guardar imagen como…
dialog-save-image-title = Guardar imagen como
image-copied = Imagen copiada
image-not-copied = El portapapeles no aceptó la imagen
image-copy-failed = No se pudo copiar la imagen: { $error }
image-not-encrypted = La imagen guardada no está cifrada: quien obtenga { $file } puede verla. ¿Guardarla de todos modos?
image-saving = Guardando { $file }…
image-saved = Imagen guardada en { $file }
image-not-saved = Imagen no guardada
image-save-failed = No se pudo guardar la imagen: { $error }
dialog-export-title = Exportar como HTML
export-not-encrypted = La exportación no está cifrada: quien obtenga { $file } puede leerlo y ver sus imágenes. ¿Exportar de todos modos?
exporting = Exportando { $file }…
exported = Exportado a { $file }. Ábrelo en un navegador; Imprimir ▸ Guardar como PDF hace un PDF.
not-exported = No exportado
export-failed = No se pudo exportar: { $error }
context-column-select = Selección por columnas
context-copy-line-number = Copiar número de línea
copied-line-number = Número de línea copiado: { $number }
context-copy-line-at = Copiar línea n.º…
copy-line-prompt = Copiar la línea:
copied-line-at = Línea { $number } copiada
context-duplicate-line = Duplicar línea
context-delete-line = Eliminar línea
scroll-line = Línea { $line } de { $total }
cut-done = Cortado
menu-group-file = Archivo
menu-group-edit = Editar
menu-group-search = Buscar
menu-group-view = Ver
menu-group-window = Ventana
menu-group-help = Ayuda
menu-new-tab = Pestaña nueva
menu-open = Abrir…
menu-open-recent = Abrir reciente
menu-open-files = Archivos abiertos…
menu-save = Guardar
menu-save-as = Guardar como…
menu-save-encrypted = Guardar cifrado…
menu-save-utf8 = Guardar como UTF-8
encoding-now-utf8 = { $file } se guarda ahora como UTF-8
menu-export-html = Exportar como HTML…
menu-key = Clave de cifrado
menu-key-back-up = Respaldar clave…
menu-key-restore = Restaurar clave…
menu-key-where = ¿Dónde está mi clave?
key-created-title = Se creó tu clave de cifrado
key-created-text = Está en { $path }. Sin ella, los archivos cifrados con ella no se pueden abrir, tampoco tras formatear ni en otro equipo. ¿Guardar ahora una copia de respaldo, protegida con una contraseña?
key-created-later = Más tarde
key-created-back-up = Respaldar ahora…
dialog-key-backup-title = Respaldar la clave
dialog-key-restore-title = Restaurar una clave
key-none-yet = Aún no hay clave: se crea la primera vez que guardas un archivo con Mi clave.
key-backed-up = Clave respaldada en { $file }. Guárdala, y su contraseña, en otro lugar que no sea este equipo.
key-restored = Clave restaurada: los archivos cifrados con ella se abren de nuevo.
key-same = Esa ya es tu clave.
key-replace-question = Ya tienes otra clave, y los archivos cifrados con ella la necesitarán. ¿Reemplazarla? La actual se guarda como key-old.txt junto a ella.
key-replaced = Clave restaurada. La anterior se guardó como { $file }.
key-not-a-key = { $file } no es una clave ni un respaldo de clave.
key-not-restored = Clave no restaurada.
key-restore-failed = No se pudo restaurar la clave: { $error }
key-choice = Clave de cifrado: 1 = respaldar, 2 = restaurar, 3 = dónde está (Esc cancela)
key-backup-now = Clave nueva creada en { $path }. Sin ella no se pueden abrir los archivos cifrados. ¿Respaldarla ahora? (s/n)
key-replace-question-console = Ya tienes otra clave, y los archivos cifrados con ella la necesitarán. ¿Reemplazarla? La actual se guarda como key-old.txt. (s/n)
key-where-console = Tu clave es { $path }
key-where-none-console = Aún no hay clave. Se creará aquí la primera vez que guardes un archivo con Mi clave: { $path }
password-key-backup = Contraseña para el respaldo de la clave { $file } (necesaria para restaurarla):
browser-title-key-backup = Respaldar la clave en — { $dir }
browser-title-key-restore = Restaurar una clave desde — { $dir }
key-where-title = Tu clave de cifrado
key-where-none = Aún no hay clave. Se creará aquí la primera vez que guardes un archivo con Mi clave:
key-where-copy = Copiar ruta
menu-settings-folder = Carpeta de configuración…
settings-folder-title = Carpeta de configuración
settings-folder-text = Aquí se guardan tu configuración, tu clave de cifrado (key.txt) y tus cambios sin guardar (unsaved). Para pasar a otro equipo, cierra aued en ambos y copia toda esta carpeta al mismo lugar en el otro. Contiene tu clave: guarda la copia en un lugar seguro.
settings-folder-open = Abrir carpeta
settings-folder-failed = No se pudo abrir la carpeta: { $error }
menu-path = Ruta
path-copy-full = Copiar ruta completa
path-copy-folder = Copiar ruta de la carpeta
path-open-folder = Abrir carpeta contenedora
path-copied = Copiado: { $path }
path-not-saved = Esta pestaña aún no se ha guardado
path-choice = Copiar ruta: 1 = ruta completa, 2 = carpeta (Esc cancela)
path-not-saved-console = Este archivo aún no se ha guardado
menu-close-tab = Cerrar pestaña
recent-none = Todavía no hay archivos recientes.
recent-missing = { $file } ya no existe; se quitó de la lista.
open-files-title = Archivos abiertos
open-files-filter = Filtrar por nombre, carpeta o número
open-files-none = Ninguna pestaña coincide
tab-menu-close = Cerrar
tab-menu-close-others = Cerrar las demás
tab-menu-close-right = Cerrar las de la derecha
tab-menu-close-left = Cerrar las de la izquierda
tab-menu-move-start = Mover al inicio
tab-menu-move-end = Mover al final
tab-menu-first = Primera pestaña
tab-menu-last = Última pestaña
tab-menu-goto = Ir a la pestaña…
tab-menu-other-view = Abrir en la otra vista
tab-menu-move-to = Mover a…
tab-menu-clone-to = Clonar en…
group-choice-move = Mover a
group-choice-clone = Clonar en
group-choice-view = { $side }: { $name }
group-choice-view-numbered = { $side } { $number }: { $name }
group-side-left = Vista izquierda
group-side-right = Vista derecha
group-side-above = Vista de arriba
group-side-below = Vista de abajo
group-choice-right = Vista nueva a la derecha
group-choice-below = Vista nueva abajo
tab-menu-rename = Renombrar…
rename-title = Renombrar
rename-label = Nombre
renamed = Renombrado a { $name }
rename-exists = { $name } ya existe
rename-invalid = El nombre no puede estar vacío ni contener / o \
rename-failed = No se pudo renombrar: { $error }
menu-zoom-in = Acercar
menu-zoom-out = Alejar
menu-zoom-reset = Restablecer zoom ({ $percent }%)
zoom-level = Zoom { $percent }%
menu-zoom-default = Usar este zoom en pestañas nuevas
zoom-default-set = Las pestañas nuevas se abrirán al { $percent }%
zoom-indicator-tip = El zoom de esta pestaña; haz clic para restablecerlo
menu-word-wrap = Ajuste de línea
menu-line-highlight = Resaltar línea actual
menu-selection-matches = Resaltar coincidencias de la selección
menu-line-numbers = Números de línea
menu-split-right = Dividir a la derecha
menu-split-down = Dividir abajo
menu-unsplit = Quitar división
menu-other-view = Vista siguiente
menu-theme = Tema
menu-language = Idioma
theme-system = Sistema
theme-light = Claro
theme-dark = Oscuro
menu-edit-panel = Panel de edición
menu-key-bar = Barra de teclas
menu-system-file-dialogs = Diálogos de archivos del sistema
menu-reopen-files = Reabrir archivos al iniciar
reopen-failed = No se pudieron reabrir { $count } archivos de la última sesión
menu-keep-unsaved = Conservar cambios sin guardar
unsaved-restored = Volvieron los cambios sin guardar de la última vez ({ $count } pestañas)
unsaved-report-title = De vuelta de la última vez
unsaved-not-found = No encontrado (su texto está en una pestaña sin nombre):
unsaved-changed = Cambió en el disco desde entonces (guardar reemplazará ese cambio):
unsaved-password = Tenía contraseña (su texto está en una pestaña sin nombre; guárdalo de nuevo):
unsaved-lost = No se pudo recuperar (sin clave, o dañado):
unsaved-failed = No se pudo abrir:
unsaved-keep-failed = No se pudieron conservar los cambios sin guardar: { $error }
unsaved-open-failed = No se pueden conservar los cambios sin guardar: { $error }
unsaved-off-question = Los cambios sin guardar ya no se conservarán, y se borrarán los conservados ahora. Al salir se volverá a preguntar por cada pestaña sin guardar. ¿Desactivarlo?
dialog-open-title = Abrir
dialog-save-title = Guardar como
dialog-save-encrypted-title = Guardar cifrado
dialog-all-files = Todos los archivos
menu-keyboard-on-tap = Teclado al tocar
menu-keyboard-suggestions = Sugerencias del teclado
keybar-esc = Esc
keybar-ctrl = Ctrl
keybar-alt = Alt
keybar-shift = Mayús
keybar-home = Inicio
keybar-end = Fin
keybar-pgup = RePág
keybar-pgdn = AvPág
keybar-up = Arriba
keybar-down = Abajo
keybar-left = Izquierda
keybar-right = Derecha
keybar-keyboard = Mostrar u ocultar el teclado
menu-keyboard-space = Espacio para el teclado…
keyboard-space-title = Espacio para el teclado
keyboard-space-off = No
keyboard-space-percent = { $percent }% de la ventana
keyboard-space-band = Espacio para el teclado — toca para ocultar
panel-move = Mover
panel-select = Seleccionar
panel-edit = Editar
panel-left = Izquierda
panel-right = Derecha
panel-up = Arriba
panel-down = Abajo
panel-word-left = Palabra anterior
panel-word-right = Palabra siguiente
panel-page-up = Página arriba
panel-page-down = Página abajo
panel-line-start = Inicio de línea
panel-line-middle = Mitad de línea
panel-line-end = Fin de línea
panel-goto = Ir a línea
panel-document-start = Inicio del documento
panel-document-end = Fin del documento
panel-mark = Marcar inicio
panel-copy-word = Copiar palabra
panel-copy-line = Copiar línea
panel-copy-previous-line = Copiar línea anterior
panel-copy-next-line = Copiar línea siguiente
panel-delete = Suprimir
menu-find = Buscar
menu-find-tabs = Buscar en todas las pestañas…
menu-replace = Reemplazar
menu-goto = Ir a la línea
menu-read-only = Solo lectura
menu-help = Ayuda
menu-quit = Salir
menu-about = Acerca de aued
about-title = aued — Aurlen Editor
about-version = Versión { $version }
about-description = Un editor de texto sencillo y muy ligero.
about-copyright = Copyright 2026 Enrique Israel Aguilar Avila
about-license = Con licencia Apache, versión 2.0.
about-copy-link = Copiar enlace
about-link-copied = Enlace copiado
about-licenses = Licencias
menu-maximized = Maximizada
menu-full-screen = Pantalla completa (F11)
menu-larger = Ventana más grande
menu-smaller = Ventana más pequeña
menu-fit-screen = Ajustar ventana a la pantalla
menu-center-window = Centrar ventana
menu-move-window = Mover ventana…
move-title = Mover ventana
move-up = Arriba
move-down = Abajo
move-left = Izquierda
move-right = Derecha
move-center = Centrar
move-done = Listo

## Android: archivos en el almacenamiento compartido

storage-access-question = Para abrir y guardar archivos fuera de su propia carpeta, aued necesita "Acceso a todos los archivos". ¿Permitirlo en la siguiente pantalla?
storage-app-folder-only = Sin "Acceso a todos los archivos", solo se muestra la carpeta propia de aued
