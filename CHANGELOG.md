# Changelog

## [1.5.0](https://github.com/cheesymoon/drausible/compare/v1.4.1...v1.5.0) (2026-12-16)


### Features

* add a Goals tab to the dashboard ([b22ebf9](https://github.com/cheesymoon/drausible/commit/b22ebf99c2218da1774d34c1ba7a6af3aa015979))
* add a Last 24 hours range to the dashboard ([befd164](https://github.com/cheesymoon/drausible/commit/befd164038500c7b803c27dbb019d1124ee16d15))
* add a Properties tab, and open some goals up into their links, files and pages ([14e4e64](https://github.com/cheesymoon/drausible/commit/14e4e64fb9cc68471c5b67eb0c3200b30875c649))
* add entry/exit pages and UTM breakdowns to the dashboard ([05272f3](https://github.com/cheesymoon/drausible/commit/05272f3eb55bf94ee761aa0b82858a39e127efc7))
* add more reports to the dashboard tabs, with a full list behind each ([bb91344](https://github.com/cheesymoon/drausible/commit/bb91344851ca517528fb22c861d02337719ab5e4))
* fade the tab bar at the end where tabs are out of sight ([42c0210](https://github.com/cheesymoon/drausible/commit/42c0210063f44a33b3f96ae1e6d8555de39d56a9))
* filter the dashboard by tapping a row ([51bd3a3](https://github.com/cheesymoon/drausible/commit/51bd3a36d0573ad37882a45b0e8aa52ecbfc5a43))
* show the hour in the chart tooltip ([e930347](https://github.com/cheesymoon/drausible/commit/e930347bf749fe40a1f223501838a42f1000f6f7))
* show the last 24 hours on the site list ([6f20629](https://github.com/cheesymoon/drausible/commit/6f206294413adc4bbb67e11ab118459b1db5b097))


### Bug Fixes

* check that a site exists before adding it ([4d58392](https://github.com/cheesymoon/drausible/commit/4d58392829187171fef73f2e0ef9004efa1611d8))
* connect to servers with a self-signed certificate ([5a3a0c5](https://github.com/cheesymoon/drausible/commit/5a3a0c581f92afec970f8d15f8c9472698dd544a))
* hide the "(not set)" row in UTM breakdowns ([ae5493e](https://github.com/cheesymoon/drausible/commit/ae5493e1aeabe75d19f1421cc83ea7364a7fec8f))
* include imported data in the stats ([e389ba9](https://github.com/cheesymoon/drausible/commit/e389ba91d86254bb8d49ccecff60df5709b8f1b6))
* keep a backup import from being overwritten by a version check ([bdd2313](https://github.com/cheesymoon/drausible/commit/bdd2313b2968618ec36d94192c2e3a1a24f6ec99))
* keep the add-site check honest while it runs ([3e25707](https://github.com/cheesymoon/drausible/commit/3e25707025134359f68dd635049da7d03045dbfd))
* keep UTM lists full after dropping the placeholder row ([e6265ce](https://github.com/cheesymoon/drausible/commit/e6265ce808c400d8ad5e5ec234d6fac23586a0b6))
* stop Re-check from queueing its message ([8585ba2](https://github.com/cheesymoon/drausible/commit/8585ba294c152509c5e988e9d92475ab0e33f4f7))

## [1.4.1](https://github.com/cheesymoon/drausible/compare/v1.4.0...v1.4.1) (2026-08-27)


* Change how F-Droid picks the Flutter version it builds with. The app itself is unchanged.

## [1.4.0](https://github.com/cheesymoon/drausible/compare/v1.3.3...v1.4.0) (2026-08-26)


* Ask you to confirm before saving a server that uses plain http, where the API key and your stats cross the network unencrypted. Tor .onion addresses are left alone.

## [1.3.3](https://github.com/cheesymoon/drausible/compare/v1.3.2...v1.3.3) (2026-08-23)


* Remove Play Store packaging data from the APK.

## [1.3.2](https://github.com/cheesymoon/drausible/compare/v1.3.1...v1.3.2) (2026-08-15)


* Rewrite the F-Droid listing text. The app itself is unchanged

## [1.3.1](https://github.com/cheesymoon/drausible/compare/v1.3.0...v1.3.1) (2026-08-13)


* Push Drausible to F-Droid. Same signature there and on the GitHub release
* Shrink the downloadable binary size: split builds by processor kind

## [1.3.0](https://github.com/cheesymoon/drausible/compare/v1.2.0...v1.3.0) (2026-08-13)

* Push Drausible to F-Droid. Same signature there and on the GitHub release
* Shrink the downloadable binary size: split builds by processor kind

## [1.2.0](https://github.com/cheesymoon/drausible/compare/v1.1.0...v1.2.0) (2026-08-13)


### Features

* **backup:** carry a config between devices without exposing the keys ([0594e8f](https://github.com/cheesymoon/drausible/commit/0594e8f852e30e4c882d859e7dab028ff1eb3f81))
* **sites:** pull the site list to refresh it ([08d5af5](https://github.com/cheesymoon/drausible/commit/08d5af53a1585b4ace667a254fa234f534c87048))

## [1.1.0](https://github.com/cheesymoon/drausible/compare/v1.0.0...v1.1.0) (2026-08-11)


- Visits and views per visit on the dashboard, next to the metrics that were
  already there.
- Servers too old to report those two keep working. The request falls back to
  the four metrics v1 has always had, and the dashboard leaves the two cards out
  rather than showing a zero it made up.

## 1.0.0 - 2026-08-10

First release.

- Any number of Plausible servers, each with its own base URL and stats API key.
- Sites you add by their site ID, each listed with a visitor count and a sparkline.
- Dashboard with visitors, pageviews, bounce rate and visit duration, a visitors-over-time chart,
  and ranges from a single day out to 12 months or a custom pair of dates.
- Breakdowns by page, source, country and device, with a switch between device type, browser and OS.
- Live visitor count that polls every 30 seconds while the dashboard is open.
- Support for servers old enough to only speak the v1 stats API. The app probes for the version once
  and remembers it.
- Per-server SOCKS5 proxy, so servers reachable only through Tor work with Orbot.
- Light and dark themes.
