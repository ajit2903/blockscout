# SPDX-License-Identifier: LicenseRef-Blockscout
defmodule Explorer.Chain.Beacon.DepositTest do
  use Explorer.DataCase

  alias Explorer.Chain.Beacon.Deposit
  alias Explorer.Chain.{Data, Hash}

  @deposit_event_signature "0x649BBC62D0E31342AFEA4E5CD82D4049E7E1EE912FC0889AA790803BE39038C5"

  describe "get_logs_with_deposits/4" do
    test "fetches logs matched by `address_id` and by the legacy `address_hash` while the optimized fields migration is in progress" do
      set_fill_logs_optimized_fields_migration_started()

      deposit_contract_address = insert(:address)
      {:ok, first_topic} = Hash.Full.cast(@deposit_event_signature)

      transaction =
        :transaction
        |> insert(to_address: deposit_contract_address)
        |> with_block()

      log_params = [
        block: transaction.block,
        block_number: transaction.block_number,
        transaction: transaction,
        address: deposit_contract_address,
        first_topic: first_topic
      ]

      # already migrated log, matched by `address_id`
      insert(:log, log_params ++ [index: 1, address_hash: nil])
      # not yet migrated log, matched by the legacy `address_hash`
      insert(:log, log_params ++ [index: 2, address_mapping: nil])
      # re-imported log with both fields filled, returned once
      insert(:log, log_params ++ [index: 3])
      # log of another address
      insert(:log, log_params ++ [index: 4, address: insert(:address), address_mapping: nil])
      # log with another first topic
      insert(:log, log_params ++ [index: 5, first_topic: nil, address_hash: nil])

      logs = Deposit.get_logs_with_deposits(deposit_contract_address.hash, transaction.block_number - 1, 0, 10)

      assert [1, 2, 3] == Enum.map(logs, & &1.index)

      assert Enum.all?(logs, fn log ->
               log.block_number == transaction.block_number and log.transaction_hash == transaction.hash and
                 log.from_address_hash == transaction.from_address_hash and log.first_topic == first_topic
             end)
    end

    test "respects the limit and the paging key while the optimized fields migration is in progress" do
      set_fill_logs_optimized_fields_migration_started()

      deposit_contract_address = insert(:address)
      {:ok, first_topic} = Hash.Full.cast(@deposit_event_signature)

      transaction =
        :transaction
        |> insert(to_address: deposit_contract_address)
        |> with_block()

      log_params = [
        block: transaction.block,
        block_number: transaction.block_number,
        transaction: transaction,
        address: deposit_contract_address,
        first_topic: first_topic
      ]

      insert(:log, log_params ++ [index: 1, address_hash: nil])
      insert(:log, log_params ++ [index: 2, address_mapping: nil])
      insert(:log, log_params ++ [index: 3, address_hash: nil])

      assert [1] ==
               deposit_contract_address.hash
               |> Deposit.get_logs_with_deposits(transaction.block_number - 1, 0, 1)
               |> Enum.map(& &1.index)

      assert [2, 3] ==
               deposit_contract_address.hash
               |> Deposit.get_logs_with_deposits(transaction.block_number, 1, 10)
               |> Enum.map(& &1.index)
    end

    test "fills `data` of logs stored with `compressed_data` only" do
      deposit_contract_address = insert(:address)
      {:ok, first_topic} = Hash.Full.cast(@deposit_event_signature)

      transaction =
        :transaction
        |> insert(to_address: deposit_contract_address)
        |> with_block()

      log_params = [
        block: transaction.block,
        block_number: transaction.block_number,
        transaction: transaction,
        address: deposit_contract_address,
        first_topic: first_topic
      ]

      compressed_data = %Data{bytes: <<1, 2, 3>>}
      legacy_data = %Data{bytes: <<4, 5, 6>>}

      # imported by v12+: the payload is stored in `compressed_data` only
      insert(:log, log_params ++ [index: 1, data: nil, compressed_data: compressed_data])
      # not processed by the `fill_logs_compressed_data` migration yet
      insert(:log, log_params ++ [index: 2, data: legacy_data, compressed_data: nil])

      assert [{1, compressed_data}, {2, legacy_data}] ==
               deposit_contract_address.hash
               |> Deposit.get_logs_with_deposits(transaction.block_number - 1, 0, 10)
               |> Enum.map(&{&1.index, &1.data})
    end

    test "fills `data` of logs stored with `compressed_data` only while the optimized fields migration is in progress" do
      set_fill_logs_optimized_fields_migration_started()

      deposit_contract_address = insert(:address)
      {:ok, first_topic} = Hash.Full.cast(@deposit_event_signature)

      transaction =
        :transaction
        |> insert(to_address: deposit_contract_address)
        |> with_block()

      log_params = [
        block: transaction.block,
        block_number: transaction.block_number,
        transaction: transaction,
        address: deposit_contract_address,
        first_topic: first_topic
      ]

      migrated_log_data = %Data{bytes: <<1, 2, 3>>}
      legacy_log_data = %Data{bytes: <<4, 5, 6>>}

      # matched by `address_id`
      insert(:log, log_params ++ [index: 1, address_hash: nil, data: nil, compressed_data: migrated_log_data])
      # matched by the legacy `address_hash`
      insert(:log, log_params ++ [index: 2, address_mapping: nil, data: nil, compressed_data: legacy_log_data])

      assert [{1, migrated_log_data}, {2, legacy_log_data}] ==
               deposit_contract_address.hash
               |> Deposit.get_logs_with_deposits(transaction.block_number - 1, 0, 10)
               |> Enum.map(&{&1.index, &1.data})
    end

    test "includes logs when transaction.block_consensus is nil and block is consensus" do
      deposit_contract = insert(:address)
      actual_block = insert(:block, consensus: true)
      transaction = insert(:transaction) |> with_block(actual_block, block_consensus: nil)

      actual_log =
        insert(:log,
          address: deposit_contract,
          block: actual_block,
          transaction: transaction,
          first_topic: @deposit_event_signature
        )

      assert [actual_log.transaction_hash] ==
               Deposit.get_logs_with_deposits(
                 deposit_contract.hash,
                 -1,
                 -1,
                 10
               )
               |> Enum.map(& &1.transaction_hash)
    end

    test "filters logs by configured wallet addresses" do
      deposit_contract = insert(:address)
      actual_block = insert(:block, consensus: true)
      allowed_transaction = insert(:transaction) |> with_block(actual_block)
      blocked_transaction = insert(:transaction) |> with_block(actual_block)

      allowed_log =
        insert(:log,
          address: deposit_contract,
          block: actual_block,
          transaction: allowed_transaction,
          first_topic: @deposit_event_signature
        )

      _blocked_log =
        insert(:log,
          address: deposit_contract,
          block: actual_block,
          transaction: blocked_transaction,
          first_topic: @deposit_event_signature
        )

      assert [allowed_log.transaction_hash] ==
               Deposit.get_logs_with_deposits(
                 deposit_contract.hash,
                 -1,
                 -1,
                 10,
                 [to_string(allowed_transaction.from_address_hash)]
               )
               |> Enum.map(& &1.transaction_hash)
    end

  end
end
