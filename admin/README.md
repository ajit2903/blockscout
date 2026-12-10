# Admin authentication

The admin panel uses GitHub OAuth and only grants access to explicitly
allowlisted GitHub user IDs.

## Local development

Install dependencies with `npm install`, then start the admin server with
`npm run admin`. It listens on `127.0.0.1:3000`; open
`http://localhost:3000/admin` to access the login page.

## GitHub OAuth app

Create an OAuth app in GitHub under **Settings → Developer settings → OAuth
Apps**. Set:

- Homepage URL: the Vercel deployment URL
- Authorization callback URL:
  `https://<deployment-domain>/api/admin/callback`

Do not enable wildcard callback URLs.

## Vercel environment variables

Configure these variables for the Production environment and redeploy:

- `GITHUB_CLIENT_ID`: OAuth app client ID
- `GITHUB_CLIENT_SECRET`: OAuth app client secret
- `GITHUB_ADMIN_IDS`: comma-separated numeric GitHub user IDs allowed to sign in
- `ADMIN_SESSION_SECRET`: random secret containing at least 32 bytes
- `ETHEREUM_RPC_URL`: Ethereum JSON-RPC endpoint
- `BEACON_API_URL`: optional Beacon REST API base URL for validator lookups

`ADMIN_COOKIE_SECURE=false` is available only for local HTTP development.

The OAuth request intentionally omits `redirect_uri`, so GitHub uses the
Authorization callback URL registered on the OAuth app. Configure one exact
callback URL for the production deployment.

After sign-in, the dashboard displays the GitHub login and numeric ID from the
signed admin session. Only IDs in `GITHUB_ADMIN_IDS` receive access.

Allowlisted admins can supply a per-request target address when scanning
Blockscout blocks or filtering beacon-chain withdrawals. This does not persist
or change a validator's consensus-layer withdrawal credentials; `TARGET_ADDRESS`
remains the fallback when the form field is empty.

The **Beacon Validator Lookup** panel retrieves one validator by decimal index
or 48-byte public key from
`<BEACON_API_URL>/eth/v1/beacon/states/head/validators/{validator_id}`.
The standard Beacon API does not provide cursor pagination for the full
validator registry, so the admin panel intentionally uses a single-validator
lookup rather than loading an unbounded response.

When `DISABLE_ADMIN_AUTH=true`, per-request target-address overrides are denied;
local development uses the trusted server-side `TARGET_ADDRESS` value instead.

## Live blocks

The dashboard shows the latest 10 blocks from `ETHEREUM_RPC_URL` and refreshes
the list every 12 seconds while the page is visible. Select a block number to
open it in the block-inspection form.

## Balance and ETH transfers

The dashboard displays the live balance of the configured `TARGET_ADDRESS`.
If it is not set, the balance checker uses its documented default address.

Live **Send ETH** transfers use an injected browser wallet such as MetaMask.
Connect the intended account, use the same chain as the dashboard RPC, and
verify the pre-filled recipient before approving each transaction in the wallet.
Split transfers require one wallet approval per part. The admin send API only
prepares dry runs; it does not sign or broadcast transactions, and the dashboard
does not request or store a wallet private key.

The separate **Withdraw Block Funds** workflow remains distinct: it scans
execution-block withdrawal records and its broadcast path still requires a
server-side signer. It does not withdraw stake or modify validator withdrawal
credentials.
