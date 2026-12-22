# Shepherd • Bundled market data

[Roadmap](ROADMAP.md) · [Status](STATUS.md)

`Sources/Portfolio/BundledMarketData.swift` holds version 1, retrieved 2026-12-21. It covers April 1953 to November 2026, 884 months. Growth odds and stress tests use it. The app never downloads it.

## What is included

| Data | Publisher | Downloaded from | Terms |
|---|---|---|---|
| Consumer prices, CPI-U, not seasonally adjusted | US Bureau of Labor Statistics | [CPIAUCNS](https://fred.stlouisfed.org/series/CPIAUCNS) | [Public domain, citation requested](https://www.bls.gov/opub/copyright-information.htm) |
| 10-year Treasury yield, monthly average | Federal Reserve Board, H.15 | [GS10](https://fred.stlouisfed.org/series/GS10) | [Public domain, citation requested](https://www.federalreserve.gov/disclaimer.htm) |
| 3-month Treasury bill rate, monthly average | Federal Reserve Board, H.15 | [TB3MS](https://fred.stlouisfed.org/series/TB3MS) | [Public domain, citation requested](https://www.federalreserve.gov/disclaimer.htm) |

FRED tags all three series “Public Domain: Citation Requested”. Its pages also carry a general copyright line for graph data. Only the agencies’ figures are used here. This is a reading of the published terms, not legal advice, so check them again before selling or widely distributing the app.

The price index was compared with the BLS’s own data service: 887 months, no differences. BLS published no index for October 2025. That gap stays empty and the two monthly changes around it are skipped.

SHA-256 of the downloaded CSV files:

- CPIAUCNS `f6db628852b6dc4cb4a7b5c881ccaba61f2ea12edbf7fb16df564b3017be4876`
- GS10 `8c689104d326b3d239b5cfd4af2c6e6843aee6f8cb50d9476447a0adeaf8157a`
- TB3MS `276cea746442ecdea400333337901c0c566676a3b8e1626db2f6700ab2932f91`

## How returns are worked out

- **Bonds**: buy a 10-year bond at par, earn one month of its coupon, then sell it at the next month’s yield. Yields are monthly averages, which understates the swings.
- **Cash**: the earlier month’s bill rate, converted from a 360-day discount to a monthly return.
- **Inflation**: the change in the index from one month to the next.

## Why there is no stock history

No suitable source was found that allows redistribution.

| Source | Reason |
|---|---|
| [Kenneth French Data Library](https://mba.tuck.dartmouth.edu/pages/faculty/ken.french/data_library.html) | Doesn’t allow redistribution of the data in any form |
| [Macrohistory Database](https://www.macrohistory.net/database/) | CC BY-NC-SA 4.0, so non-commercial only |
| [Robert Shiller’s data](https://shillerdata.com/) | States no license |
| NBER Dow Jones series | Copyrighted |

The Kenneth French file was downloaded on 2026-12-21 for testing only: `F-F_Research_Data_Factors.csv`, built from the October 2026 CRSP database, SHA-256 `75e1a6eecb3fa6d5d933606b25f7b82b856c25f41da46600bcea1f3e339d80bf`. It isn’t in this repository.

The user can import a file in **Portfolio → Growth odds**. It stays in the encrypted database and isn’t added to this repository.

The built-in stress tests need stock returns for 1973–81, 2000–09 and 2007–09. When the imported file covers a period, its returns are used. Otherwise Shepherd uses a rounded path that it labels “set by Shepherd”. Those paths are approximations, not published data.

## Updating

Download all three series again, regenerate the whole table, raise `version`, and update the date and hashes here. Then run `swift test --build-system native --filter GrowthPhase12BTests`. One test compares the track record quoted in the app with a fresh check, and fails if the numbers have moved.
