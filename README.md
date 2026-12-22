<p align="center">
  <img src="docs/media/readme/hero.png" alt="Trimmy — Your first day on Wall Street. Learn stocks by playing." width="100%" />
</p>

<h1 align="center">Learn stocks by playing.</h1>

<p align="center">
  Trimmy is a Wall Street simulation game. Buy your first practice stock, explain your decisions, and work your way from Rookie to Analyst.
</p>

<p align="center">
  <a href="https://trimmy-submission.vercel.app/"><strong>Watch the demo</strong></a>
  &nbsp;·&nbsp;
  <a href="https://trimmy-submission.vercel.app/try"><strong>Try Trimmy</strong></a>
  &nbsp;·&nbsp;
  <a href="https://trimmy-submission.vercel.app/pitch"><strong>Pitch &amp; deck</strong></a>
  &nbsp;·&nbsp;
  <a href="docs/DEVELOPMENT.md"><strong>Run it locally</strong></a>
</p>

<p align="center">
  <strong>$TRIMMY on Solana:</strong> <code>7yQ9X5YRur49ZB6Hq4iPxdGt1qXqRdnwrReRj93Bpump</code><br />
  <sub>Community token that supports Trimmy's development. You don't need it to play, and it isn't a stock or a share in Trimmy.</sub>
</p>

## Your first day

Buying a stock is getting easier. Knowing **what to buy, and why**, is still the hard part.

Trimmy gives you a desk before it asks you to become an investor. Pick a company, choose an amount, review your first paper order, and celebrate your first position. Then create your trader profile or explicitly continue as a guest.

Your Desk brings together what you own, your next assignment, and a quick way to trade. Paper and Real are separate modes: purple for practice, green for your wallet.

<p align="center">
  <img src="docs/media/readme/workday.png" alt="Actual Seeker app: the practice Desk, illustrated Career path, and Sal's morning-brief evidence challenge" width="100%" />
</p>

## Clock in. Make the call.

You are the new intern. Sal has an update on his desk. Sales are up—but did the company actually make more profit?

Read the figures. Pin the evidence. Make a decision. File your answer and find out what you missed. These are short, playable workdays with characters, sound, and feedback. The first **20 assignments** each have three stages: **inspect → decide → hand off**.

Completed work earns **Trims**, the game's progression points. Your rank, streak, and next assignment give you a reason to return. New workdays can be published through the API using the existing activity types, without shipping a new app.

[See how workdays are authored →](content/workdays/README.md)

## Look past the ticker

Find a company, explore its tokenized stock, inspect the price history, and see your position. Market research connects the game to the decisions people make outside it. Written trade reasons make the *why* part of the experience.

<p align="center">
  <img src="docs/media/readme/market.png" alt="Actual app: tokenized-stock discovery and a Meta asset page with price history and a simulated position" width="100%" />
</p>

## A path from practice to ownership

When a player chooses Real mode, the Desk changes to the wallet's cash balance. Fast buy and asset orders follow that choice throughout the app. Add money brings together an onchain deposit address and card checkout, with automatic balance and order-status checks.

The Solana execution path uses Privy for the user's wallet and Jupiter for a reviewed stock-token trade. The server validates the transaction before the user signs, then checks its result onchain.

Android builds also include optional Mobile Wallet Adapter funding: SOL or USDC moves from a compatible external wallet into the user's existing Trimmy wallet. See [setup and verification](docs/DEVELOPMENT.md#android-wallet-funding).

**Current build:** the game, paper trading, market research, and wallet reads are implemented. Live trading covers every stock and fund token the Market lists from xStocks, Ondo, Backpack, PreStocks and Tessera, paired with USDC: 541 on September 28, including S&P 500, Nasdaq, gold, silver, oil and copper funds. Tokens are admitted automatically when a curated listing and the issuer's on-chain identity agree, and every order is reviewed, simulated and checked against the market price. Ondo's tokens trade through market makers in the US sessions Ondo sets for each token, and every Market token shows its state: open, paused, or closed with the time it next opens. Before the first order the app shows the issuer's disclosure and warning, and the server refuses a quote until the user accepts that issuer's current eligibility statement. Every Market token that cannot be traded shows why. These checks moved no money. Routes can change, and an accepted statement is not legal eligibility approval.

The demo records a completed $2 AAPLx buy and updated holdings. Crossmint card checkout remains in staging and does not fund a mainnet purchase; funded crypto purchases use the Solana wallet. Real balances and holdings stay separate from the practice ledger. [See what is verified and what still needs work →](docs/PRODUCTION-READINESS.md)

## Under the hood

```mermaid
flowchart LR
  App[Flutter app] --> API[Trimmy API]
  Web[React web app] --> API
  App --> Privy[Privy · identity and wallet]
  API --> DB[(PostgreSQL · game and ledger)]
  API --> Tokens[Tokens.xyz · stock data]
  API --> RPC[Solana RPC · balances and holders]
  API --> Jupiter[Jupiter · trade preparation]
  API --> Crossmint[Crossmint · onramp]
  Privy --> Sign[User approves signature]
  Sign --> Solana[Solana · confirmation]
```

| Part | Responsibility |
| --- | --- |
| **Flutter** | Native app, animated world, onboarding, Desk, Market, Career and Profile |
| **Fastify + TypeScript** | Authenticated APIs, quotes, order checks and progression |
| **PostgreSQL** | Paper ledger, saved decisions, workdays, rewards and account state |
| **Privy** | Sign-in and embedded wallet; server code does not receive the wallet's private key |
| **Tokens.xyz + Solana RPC** | Stock discovery, charts, wallet balances and public token accounts |
| **Jupiter + Crossmint** | Supported Solana execution and staging card funding |

Solana is the implemented chain for this submission. Sui, Base and BNB are expansion plans, not shipped trading integrations.

## Run it locally

Use **Node 24**, **npm 10.9.8**, and **Flutter 3.44.2**.

```bash
npm ci
node tool/prepare-public-assets.mjs
npm run dev:api
```

In another terminal:

```bash
cd apps/mobile
flutter pub get --enforce-lockfile
cp account-config.example.json account-config.local.json
# Set your public app identifiers and API URL in account-config.local.json.
flutter run --flavor production --dart-define-from-file=account-config.local.json
```

The unconfigured API starts on port **4100** with provider-backed features disabled. Persistent gameplay needs PostgreSQL and the configuration described in the [development guide](docs/DEVELOPMENT.md). Commercial font files, restricted library sounds and private credentials are intentionally excluded; the setup command prepares public build substitutes.

[Development](docs/DEVELOPMENT.md) · [Architecture](docs/ARCHITECTURE.md) · [Security](SECURITY.md) · [Asset credits](docs/ASSETS.md)

Checks can also run without GitHub Actions. In a clean, short-path worktree,
with Node 24, npm 10.9.8, Flutter 3.44.2 and PostgreSQL installed, run
`npm run verify:local`. This runs API/web, database integration and Android
checks, retaining a per-commit report under `~/Library/Logs/Trimmy/verify`.
Use `-- --checks api,database` for a subset, or `-- --checks ios` for an
unsigned iOS build on macOS. To check a separate marketing checkout, use
`node tool/verify-local.mjs --repo /path/to/site-checkout --checks site`.
Public font preparation changes the disposable checkout; keep your licensed
working copy separate. The Android check builds a debug APK, not a release.

Add `--publish` to report each result as a separate `local-verification/*`
GitHub commit status using your existing `gh` login. Only clean starting
checkouts can publish; source changes during checks prevent a successful
status. Logs stay local. This does not clear a billing lock, replace existing
required Actions checks or automatically run on future pushes. Run only
trusted commits; there is no unattended pull-request runner on your Mac.

---

Built for Stocklana. A first stock is a beginning. Learning why is the game.
