# IOS Camera pentru iPhone

Proiect SwiftUI / AVFoundation pentru iOS 16 sau mai nou. Include previzualizare, selectarea camerei, zoom, ISO, expunere, focus, lanternă și formatele 1080p/4K la 30/60 FPS pe care dispozitivul le acceptă. Camera IP transmite video H.264 în MP4 fragmentat și AAC când microfonul este disponibil. Panoul web oferă control, descoperire în rețea și video pentru OBS.

## Deschidere pe Mac

1. Deschide `IOSCamera.xcodeproj` în Xcode 15 sau mai nou.
2. În **Signing & Capabilities**, selectează echipa Apple și un identificator de pachet unic dacă este necesar.
3. Alege un iPhone conectat și pornește schema **IOSCamera**. Acordă accesul la cameră, microfon și rețeaua locală.
4. Păstrează aplicația deschisă pe iPhone în timpul transmisiei. Apasă **Pornește Camera IP**.

Adresa și codul de 4 cifre apar în aplicație. Deschide `http://IP-TELEFON:8080/` pe calculator. Pentru OBS, adaugă o sursă Browser cu `http://IP-TELEFON:8080/screen` și introdu codul. Camera IP nu necesită MediaMTX.

## Descoperire

`IOS-Camera-Desk-iOS.exe`, construit din `desktop/CameraDesk.cs`, caută și iPhone-uri prin HTTP în subrețeaua locală /24. Păstrează descoperirea UDP pentru Android. Recompilează cu `desktop/build.ps1` pe Windows cu .NET Framework 4.x. Selectează camera, introdu codul și se va deschide controlul în browser. Aplicația iPhone și panoul web pot căuta și alte camere. Dacă descoperirea este blocată, folosește IP-ul manual.

Portul TCP 8080 trebuie să fie accesibil în rețeaua locală. Android folosește și UDP 8081. Descoperirea TCP nu necesită dreptul Apple pentru multicast. Panoul Android existent caută doar prin UDP și poate să nu găsească automat iPhone-ul. Poate fi deschis direct prin IP.

Codul și HTTP-ul local oferă protecție limitată. Folosește o rețea privată de încredere. Setarea ATS permite HTTP pentru conectarea la IP-urile locale introduse în aplicație. Pentru distribuție publică, revizuiește politica ATS și securitatea înainte de publicare.

## Limite

- iOS poate întrerupe accesul la cameră când aplicația ajunge în fundal sau telefonul se blochează. Modul ecran negru păstrează aplicația în prim-plan și reduce luminozitatea. Nu poate trezi telefonul din blocarea fizică printr-o atingere obișnuită.
- RTMP nu este implementat în această versiune. Fluxul Camera IP și pagina pentru OBS sunt căile de transmisie incluse.
- Simulatorul nu poate valida camera sau microfonul real. Este necesar un iPhone pentru testele de captură, latență, orientare, audio și conexiune Wi-Fi.
- Aplicația Windows nu este semnată cu un certificat comercial. Windows poate afișa un avertisment despre editorul necunoscut.

## Verificare

Fluxul GitHub Actions **iOS build** compilează proiectul pentru simulator fără semnare. Un IPA instalabil necesită semnare cu o echipă Apple și un dispozitiv sau o metodă de distribuție autorizată.

## Codemagic

Fișierul `codemagic.yaml` oferă două fluxuri. **iOS Simulator** verifică compilarea fără semnare. **iPhone IPA Ad Hoc** produce un IPA pentru dispozitive înregistrate, după configurarea semnării în Codemagic.

Pentru IPA, configurează în Codemagic un certificat Apple Distribution și un profil Ad Hoc pentru `local.ioscamera.app`, care include UDID-ul iPhone-ului. Dacă folosești alt identificator, schimbă-l atât în proiectul Xcode, cât și în `codemagic.yaml`. Codemagic poate gestiona certificatele prin integrarea cu Apple Developer Portal. Sunt necesare accesul la programul Apple Developer și permisiunile corespunzătoare. Pornește manual fluxul Ad Hoc pe ramura `ios` și descarcă IPA-ul din artefacte după o compilare reușită.
