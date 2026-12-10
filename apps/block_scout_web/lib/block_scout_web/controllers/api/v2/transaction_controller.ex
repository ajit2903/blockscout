# SPDX-License-Identifier: LicenseRef-Blockscout
defmodule BlockScoutWeb.API.V2.TransactionController do
  use BlockScoutWeb, :controller

  use Utils.CompileTimeEnvHelper,
    chain_identity: [:explorer, :chain_identity]

  use Utils.RuntimeEnvHelper, chain_type: [:explorer, :chain_type]
  use OpenApiSpex.ControllerSpecs

  import BlockScoutWeb.Account.AuthController, only: [current_user: 1]

  import BlockScoutWeb.Chain,
    only: [
      next_page_params_for_state_changes: 3,
      paginate_list: 3,
      paginate_list: 4,
      put_key_value_to_paging_options: 3,
      token_transfers_next_page_params: 3,
      paging_options: 1,
      fetch_scam_token_toggle: 2,
      transaction_to_internal_transactions: 2
    ]

  import BlockScoutWeb.PagingHelper,
    only: [
      paging_options: 2,
      filter_options: 2,
      method_filter_options: 1,
      token_transfers_types_options: 1,
      type_filter_options: 1
    ]

  import Explorer.Chain.Address.MetadataPreloader,
    only: [
      maybe_preload_ens_and_metadata: 1,
      maybe_preload_ens_and_metadata: 2,
      maybe_preload_selected_meta: 2
    ]

  import Explorer.Chain.Address.Reputation, only: [reputation_association: 0]

  import Ecto.Query,
    only: [
      preload: 2
    ]

  require Logger

  alias BlockScoutWeb.AccessHelper

  alias BlockScoutWeb.API.V2.{
    BlobView,
    Ethereum.DepositController,
    Ethereum.DepositView,
    InternalTransactionsPendingStatusHelper
  }

  alias BlockScoutWeb.MicroserviceInterfaces.TransactionInterpretation, as: TransactionInterpretationService
  alias BlockScoutWeb.Models.TransactionStateHelper
  alias BlockScoutWeb.Schemas.API.V2.ErrorResponses.{ForbiddenResponse, NotFoundResponse}
  alias Explorer.Account.WatchlistAddress
  alias Explorer.{Chain, PagingOptions, Repo}
  alias Explorer.Chain.Arbitrum.Reader.API.Settlement, as: ArbitrumSettlementReader
  alias Explorer.Chain.Beacon.Deposit, as: BeaconDeposit
  alias Explorer.Chain.Beacon.Reader, as: BeaconReader
  alias Explorer.Chain.Cache.Counters.{NewPendingTransactionsCount, Transactions24hCount}
  alias Explorer.Chain.{FheOperation, Hash, SmartContract, Transaction}
  alias Explorer.Chain.Optimism.TransactionBatch, as: OptimismTransactionBatch
  alias Explorer.Chain.Scroll.Reader, as: ScrollReader
  alias Explorer.Chain.Token.Instance
  alias Explorer.Chain.ZkSync.Reader, as: ZkSyncReader
  alias Indexer.Fetcher.OnDemand.FirstTrace, as: FirstTraceOnDemand
  alias Indexer.Fetcher.OnDemand.NeonSolanaTransactions, as: NeonSolanaTransactions

  action_fallback(BlockScoutWeb.API.V2.FallbackController)

  plug(OpenApiSpex.Plug.CastAndValidate, json_render_error_v2: true)

  tags(["transactions"])

  case @chain_identity do
    {:ethereum, nil} ->
      @chain_type_transaction_necessity_by_association %{
        :beacon_blob_transaction => :optional
      }

    {:optimism, :celo} ->
      @chain_type_transaction_necessity_by_association %{
        [gas_token: reputation_association()] => :optional
      }

    {:eden, nil} ->
      @chain_type_transaction_necessity_by_association %{
        [fee_payer_address: [:scam_badge, :names, :smart_contract, proxy_implementations_association()]] => :optional
      }

    _ ->
      @chain_type_transaction_necessity_by_association %{}
  end

  # TODO might be redundant to preload blob fields in some of the endpoints
  # Address-info preloads for the transaction participants (from/to/created and
  # token transfer addresses) are intentionally absent here: the `transaction`
  # action loads them all in a single deduplicated pass via
  # `Chain.preload_transaction_participants/3`, and the list actions via
  # `Chain.preload_address_participants/4`.
  @transaction_necessity_by_association %{:block => :optional}
                                        |> Map.merge(@chain_type_transaction_necessity_by_association)

  @transaction_participants_necessity_by_association %{
    :scam_badge => :optional,
    :names => :optional,
    :token => :optional,
    SmartContract.association_without_abi() => :optional,
    proxy_implementations_association() => :optional
  }

  # The same associations for an item of a transaction *list*, where nothing
  # renders the contract source, so the smart contract itself is not loaded.
  # `:token` stays: `TransactionView.transaction_types/3` reports
  # `token_creation` off `created_contract_address.token`.
  @transaction_list_participant_necessity_by_association %{
    :scam_badge => :optional,
    :names => :optional,
    :token => :optional,
    proxy_implementations_association() => :optional
  }

  @transaction_address_fields [
    {:from_address_hash, :from_address},
    {:to_address_hash, :to_address},
    {:created_contract_address_hash, :created_contract_address}
  ]

  @token_transfers_necessity_by_association %{
    [token: reputation_association()] => :optional
  }

  @token_transfer_participant_necessity_by_association %{
    :scam_badge => :optional,
    :names => :optional,
    SmartContract.association_without_abi() => :optional,
    proxy_implementations_association() => :optional
  }

  @token_transfer_address_fields [
    {:from_address_hash, :from_address},
    {:to_address_hash, :to_address}
  ]

  # Transfer from/to address preloads are handled by
  # `Chain.preload_transaction_participants/3`, see
  # `@transaction_participants_necessity_by_association`.
  @token_transfers_in_transaction_necessity_by_association %{
    [token: reputation_association()] => :optional
  }

  @internal_transaction_address_preloads [
    address_preloads: [
      created_contract_address: [:scam_badge, :names, :smart_contract, proxy_implementations_association()],
      from_address: [:scam_badge, :names, :smart_contract, proxy_implementations_association()],
      to_address: [:scam_badge, :names, :smart_contract, proxy_implementations_association()]
    ]
  ]

  @api_true [api?: true]

  operation :transaction,
    summary: "Retrieve detailed information about a specific transaction",
    description: "Retrieves detailed information for a specific transaction identified by its hash.",
    parameters: [transaction_hash_param() | base_params()],
    responses: [
      ok: {"Detailed information about the specified transaction.", "application/json", Schemas.Transaction.Response},
      not_found: NotFoundResponse.response(),
      unprocessable_entity: JsonErrorResponse.response()
    ]

  @doc """
    Function to handle GET requests to `/api/v2/transactions/:transaction_hash_param` endpoint.
  """
  @spec transaction(Plug.Conn.t(), map()) :: Plug.Conn.t() | {atom(), any()}
  def transaction(conn, %{transaction_hash_param: transaction_hash_string} = params) do
    # `signed_authorizations` are not part of the necessity map on purpose: only
    # EIP-7702 (type 4) transactions have any, so they are preloaded below via
    # `Transaction.preload_signed_authorizations/2` once the type is known.
    necessity_by_association =
      case Application.get_env(:explorer, :chain_type) do
        :zksync ->
          @transaction_necessity_by_association
          |> Map.put(:zksync_batch, :optional)
          |> Map.put(:zksync_commit_transaction, :optional)
          |> Map.put(:zksync_prove_transaction, :optional)
          |> Map.put(:zksync_execute_transaction, :optional)

        :arbitrum ->
          @transaction_necessity_by_association
          |> Map.put(:arbitrum_batch, :optional)
          |> Map.put(:arbitrum_commitment_transaction, :optional)
          |> Map.put(:arbitrum_message_to_l2, :optional)
          |> Map.put(:arbitrum_message_from_l2, :optional)

        :suave ->
          @transaction_necessity_by_association
          |> Map.put(:logs, :optional)
          |> Map.put([execution_node: :names], :optional)
          |> Map.put([wrapped_to_address: :names], :optional)

        :eden ->
          Map.put(
            @transaction_necessity_by_association,
            [
              fee_payer_address: [
                :scam_badge,
                :names,
                :smart_contract,
                proxy_implementations_association()
              ]
            ],
            :optional
          )

        _ ->
          @transaction_necessity_by_association
      end

    options =
      [necessity_by_association: necessity_by_association]
      |> Keyword.merge(@api_true)

    with {:ok, transaction, _transaction_hash} <- validate_transaction(transaction_hash_string, params, options),
         preloaded <- Transaction.preload_signed_authorizations(transaction, @api_true),
         preloaded <-
           Chain.preload_token_transfers(
             preloaded,
             @token_transfers_in_transaction_necessity_by_association,
             @api_true |> fetch_scam_token_toggle(conn)
           ),
         preloaded <-
           Chain.preload_transaction_participants(
             preloaded,
             @transaction_participants_necessity_by_association,
             @api_true
           ) do
      conn
      |> put_status(200)
      |> render(:transaction, %{
        transaction:
          preloaded
          |> Instance.preload_nft(@api_true)
          |> maybe_preload_ens_and_metadata()
          |> with_chain_type_virtual_fields()
      })
    end
  end

  # Fills the virtual fields of the transaction that depend on the chain type.
  #
  # For Arbitrum, the field `arbitrum_confirmation_transaction` gets the parent
  # chain transaction that confirms the block of the transaction. A pending
  # transaction has no block, so the field gets `nil`. The confirmation is not an
  # association of the transaction, so the controller reads it after the main
  # query.
  @spec with_chain_type_virtual_fields(Transaction.t()) :: Transaction.t()
  defp with_chain_type_virtual_fields(transaction) do
    do_with_chain_type_virtual_fields(transaction, chain_type())
  end

  defp do_with_chain_type_virtual_fields(%Transaction{block_number: nil} = transaction, :arbitrum) do
    Map.put(transaction, :arbitrum_confirmation_transaction, nil)
  end

  defp do_with_chain_type_virtual_fields(%Transaction{block_number: block_number} = transaction, :arbitrum) do
    Map.put(
      transaction,
      :arbitrum_confirmation_transaction,
      ArbitrumSettlementReader.confirmation_transaction_for_rollup_block(block_number)
    )
  end

  defp do_with_chain_type_virtual_fields(transaction, _chain_type), do: transaction

  operation :transactions,
    summary: "List blockchain transactions with filtering options for status, type, and method",
    description: "Retrieves a paginated list of transactions with optional filtering by status, type, and method.",
    parameters:
      base_params() ++
        [transaction_filter_param(), transaction_type_param()] ++
        define_paging_params(["block_number", "index", "hash", "inserted_at"]),
    responses: [
      ok:
        {"List of transactions with pagination information.", "application/json",
         paginated_response(
           items: Schemas.Transaction,
           next_page_params_example: %{
             "block_number" => 23_532_302,
             "index" => 375
           }
         )},
      unprocessable_entity: JsonErrorResponse.response()
    ]

  @doc """
    Function to handle GET requests to `/api/v2/transactions` endpoint.
  """
  @spec transactions(Plug.Conn.t(), map()) :: Plug.Conn.t()
  def transactions(conn, params) do
    filter_options = filter_options(params, :validated)

    full_options =
      [
        necessity_by_association: @transaction_necessity_by_association
      ]
      |> Keyword.merge(paging_options(params, filter_options))
      |> Keyword.merge(method_filter_options(params))
      |> Keyword.merge(type_filter_options(params))
      |> Keyword.merge(@api_true)

    transactions_plus_one = Chain.recent_transactions(full_options, filter_options)

    {transactions, next_page_params} = paginate_list(transactions_plus_one, params, full_options[:paging_options])

    conn
    |> put_status(200)
    |> render(:transactions, %{
      transactions: transactions |> preload_transaction_list_participants(),
      next_page_params: next_page_params
    })
  end

  # Loads the address info of every `from`/`to`/`created_contract` participant on
  # the page in one pass, deduplicating addresses shared between items and
  # between roles of the same item. Preloading it per role through
  # `necessity_by_association` instead repeats the `address_names`, scam badge
  # and proxy implementation queries once per role.
  #
  # Runs before `maybe_preload_ens_and_metadata/2`, which writes ENS and metadata
  # into the very address structs assigned here.
  defp preload_transaction_list_participants(transactions) do
    transactions
    |> Chain.preload_address_participants(
      @transaction_address_fields,
      @transaction_list_participant_necessity_by_association,
      @api_true
    )
    |> maybe_preload_ens_and_metadata(:transactions)
  end

  operation :zksync_batch,
    summary: "List L2 transactions in a ZkSync batch",
    description: "Retrieves L2 transactions bound to a specific ZkSync batch number.",
    parameters:
      base_params() ++
        [batch_number_param()] ++ define_paging_params(["block_number", "index"]),
    responses: [
      ok:
        {"ZkSync batch transactions.", "application/json",
         paginated_response(
           items: Schemas.Transaction,
           next_page_params_example: %{
             "block_number" => 65_361_291,
             "index" => 1
           }
         )},
      unprocessable_entity: JsonErrorResponse.response()
    ]

  @doc """
    Function to handle GET requests to `/api/v2/transactions/zksync-batch/:batch_number` endpoint.
    It renders the list of L2 transactions bound to the specified batch.
  """
  @spec zksync_batch(Plug.Conn.t(), map()) :: Plug.Conn.t()
  def zksync_batch(conn, params) do
    handle_batch_transactions(conn, params, &ZkSyncReader.batch_transactions/2)
  end

  operation :arbitrum_batch,
    summary: "List L2 transactions in an Arbitrum batch",
    description: "Retrieves L2 transactions bound to a specific Arbitrum batch number.",
    parameters:
      base_params() ++
        [batch_number_param()] ++ define_paging_params(["block_number", "index"]),
    responses: [
      ok:
        {"Arbitrum batch transactions.", "application/json",
         paginated_response(
           items: Schemas.Transaction,
           next_page_params_example: %{
             "block_number" => 391_483_842,
             "index" => 0
           }
         )},
      unprocessable_entity: JsonErrorResponse.response()
    ]

  @doc """
    Function to handle GET requests to `/api/v2/transactions/arbitrum-batch/:batch_number` endpoint.
    It renders the list of L2 transactions bound to the specified batch.
  """
  @spec arbitrum_batch(Plug.Conn.t(), map()) :: Plug.Conn.t()
  def arbitrum_batch(conn, params) do
    handle_batch_transactions(conn, params, &ArbitrumSettlementReader.batch_transactions/2)
  end

  # ... rest of the file unchanged ...
end
