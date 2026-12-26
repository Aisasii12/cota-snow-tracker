# COTA — App Móvil Nativa de Nevadas (España y Andorra)

Aplicación móvil nativa en **Flutter (Android e iOS)** con estética minimalista en negros, grises y blancos (**Tema Oscuro** y **Tema Claro / Modo Nieve**) para seguir en tiempo real las nevadas y el estado de **44 estaciones de esquí de España y Andorra**.

## Funciones principales

- **Partes de nieve en tiempo real:** espesor, estado, pistas por color, remontes y kilómetros esquiables obtenidos de Infonieve (con estimación por OpenStreetMap cuando falta el dato oficial de km).
- **Meteorología por 3 cotas (Base, Media y Cima):** previsión por horas y a 7 días, cota de nieve, viento y riesgo de cierre de remontes vía Open-Meteo.
- **Histórico de 30 días:** evolución de espesor meteorológico, kilómetros y pistas abiertas combinando registros locales diarios con estimación histórica claramente diferenciada.
- **Mapa 3D interactivo:** pistas, remontes, servicios, seguimiento GPS en pista y caché de mapas offline.
- **Webcams y accesos por carretera:** cámaras en directo e historial diurno, estado de accesos y generación de partes listos para compartir.
- **Alertas de nevada y actualizaciones automáticas:** avisos nativos de inicio/fin de nevada y previsión a 48 h, además de notificaciones instantáneas de nueva versión en Android vía Firebase Cloud Messaging (FCM) con respaldo periódico (`WorkManager`).

## Descarga e instalación

Entra en la pestaña **[Releases](https://github.com/Aisasii12/cota-snow-tracker/releases)** de este repositorio:

### Android (`.apk`)
1. Descarga el archivo `cota-android-vX.Y.Z.apk` de la última Release y ábrelo en tu móvil Android para instalarlo.
2. **Actualizaciones automáticas con 1 toque:** al ser un repositorio público, no necesitas configurar ningún token (solo sería necesario si se pasara a privado). Cuando salga una nueva versión recibirás una notificación push instantánea; al tocarla podrás descargar e instalar la actualización encima sin perder favoritos ni ajustes (la caché del `.apk` se limpia automáticamente).
3. *Recomendado en Android:* concede el permiso de notificaciones al abrir la app y, si tu fabricante limita el segundo plano, pon **COTA** en **Batería → Sin restricciones**.

### iPhone / iOS (`.ipa`) — Actualizaciones fáciles en 1 toque
Cada Release incluye automáticamente `cota-ios-vX.Y.Z.ipa` compilado en macOS por GitHub Actions **y actualiza automáticamente la fuente oficial de SideStore / AltStore**:
- **Fuente automática (recomendado, 1 toque sin PC):**
  1. Instala **SideStore** (o **AltStore**) una sola vez en tu iPhone.
  2. Abre **COTA → Ajustes → Actualizaciones → `+ SideStore` / `+ AltStore`** (o añade manualmente la URL de la fuente: `https://raw.githubusercontent.com/Aisasii12/cota-snow-tracker/main/docs/altstore-source.json`).
  3. A partir de ahí, cuando salga una nueva versión, **COTA te avisará** y podrás actualizarla con **1 toque** desde el banner de la app o desde la pestaña *Actualizaciones* de SideStore/AltStore sin descargar archivos manualmente ni conectar cables.
- **Descarga directa desde COTA:** también puedes pulsar **Descargar `.ipa` y compartir** dentro de la app para enviarlo directamente a SideStore, AltStore, Feather, LiveContainer o Archivos.
- **Sideloadly (gratis desde Windows/Mac):** conecta el iPhone por cable y arrastra el archivo `.ipa`.
- **TestFlight / Apple Developer:** firma y sube el proyecto `ios/` desde Xcode.

> **Nota para instalaciones gratuitas en iOS:** activa el *Modo de desarrollador* en el iPhone (*Ajustes → Privacidad y seguridad*) y confía en el certificado desde *Ajustes → General → VPN y gestión de dispositivos*. Apple exige renovar la firma cada 7 días con cuentas gratuitas.

## Secretos de GitHub Actions

El workflow `.github/workflows/build_mobile.yml` utiliza estos secretos en **Settings → Secrets and variables → Actions** (todos opcionales salvo para firma persistente y push FCM):

- `ANDROID_KEYSTORE_BASE64`, `ANDROID_STORE_PASSWORD`, `ANDROID_KEY_PASSWORD`, `ANDROID_KEY_ALIAS`: firma estable del `.apk` para actualizar encima sin desinstalar.
- `FIREBASE_GOOGLE_SERVICES_JSON`: contenido de `google-services.json` para habilitar FCM en Android.
- `FIREBASE_SERVICE_ACCOUNT_JSON`: clave JSON de cuenta de servicio de Firebase para enviar la notificación push instantánea al publicar una Release.

## Cómo publicar una nueva versión

1. Sube la versión y el `versionCode` en `pubspec.yaml` (por ejemplo, `version: 1.4.2+23`).
2. Haz commit, crea el tag `vX.Y.Z` y súbelo:
   ```bash
   git add .
   git commit -m "release: v1.4.2"
   git tag v1.4.2
   git push origin main --tags
   ```
3. **GitHub Actions** ejecutará `flutter analyze` y `flutter test`, compilará el `.apk` y el `.ipa`, publicará la Release en GitHub y enviará automáticamente el aviso push a los móviles Android.

*(También puedes lanzar una compilación de prueba o una Release manualmente desde la pestaña **Actions → Build & Release COTA Mobile App → Run workflow**).*