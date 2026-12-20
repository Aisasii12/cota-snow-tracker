# COTA — App Móvil Nativa de Nevadas (España y Andorra)

Aplicación móvil nativa en **Flutter (Android e iOS)** con estética minimalista en negros, grises y blancos (**Tema Oscuro** y **Tema Claro / Modo Nieve**) para seguir en tiempo real las nevadas en **44 estaciones de esquí de España y Andorra**.

## Descarga e instalación

Entra en la pestaña **[Releases](https://github.com/Aisasii12/cota-snow-tracker/releases)** de este repositorio:

### Android (`.apk`)
1. Descarga `cota-android-v1.0.0.apk` en tu móvil Android y ábrelo para instalarlo.
2. **Actualizaciones automáticas dentro de la app:** ve a **Ajustes → Actualizaciones de la app**, pega un **Fine-grained Personal Access Token** de solo lectura (`Contents: Read`) para este repo privado y guarda. A partir de ese momento, cada vez que publiquemos una nueva versión (`v1.0.1`, `v1.1.0`...), la app te avisará al abrirla y podrás actualizarla con **1 toque** sin perder favoritos ni ajustes.

### iPhone / iOS (`.ipa`)
Cada Release incluye automáticamente `cota-ios-vX.Y.Z.ipa` compilado en macOS por GitHub Actions:
- **SideStore / AltStore (gratis):** descarga el `.ipa` en tu iPhone y ábrelo con SideStore o AltStore.
- **Sideloadly (gratis desde Windows/Mac):** arrastra el `.ipa` a Sideloadly con el iPhone conectado.
- **TestFlight / Apple Developer:** firma y sube el proyecto `ios/` desde Xcode.

## Cómo publicar una nueva versión (y disparar actualización automática)

1. Sube la versión en `pubspec.yaml` (por ejemplo `version: 1.0.1+2`).
2. Haz commit y crea el tag:
   ```bash
   git add .
   git commit -m "Release v1.0.1"
   git tag v1.0.1
   git push origin main --tags
   ```
3. **GitHub Actions** compilará automáticamente el nuevo `.apk` (firmado con la misma clave para actualizar encima sin desinstalar) y el nuevo `.ipa`, y creará la Release `v1.0.1`.
