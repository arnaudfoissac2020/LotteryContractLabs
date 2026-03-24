// SPDX-License-Identifier: GPL-3.0
pragma solidity ^0.8.31;

import "@openzeppelin/contracts/access/Ownable.sol";
import "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

// ─────────────────────────────────────────────────────────────────────────────
//  Step 6 — Add access control, reentrancy protection, and final polish.
//
//  What you learn here:
//    OWNABLE (OpenZeppelin)
//    • Adds an `owner` state variable and `onlyOwner` modifier
//    • Constructor now takes `initialOwner` — avoids relying on msg.sender
//      being the intended owner (safer for factory/proxy patterns)
//    • `owner()` in awardWinnings() now compiles — this was the missing piece
//      in steps 3–5
//
//    REENTRANCYGUARD (OpenZeppelin)
//    • `nonReentrant` uses a storage flag to prevent a function from being
//      called again before its first execution finishes
//    • Critical on buyTickets() (has a .call{value} refund) and withdraw()
//      (the main ETH transfer point)
//    • The storage flag approach is slightly more expensive than a transient-
//      storage guard, but is universally supported — transient storage (EIP-1153,
//      available since Solidity 0.8.28) can be used for a cheaper alternative
//      via OpenZeppelin's ReentrancyGuardTransient
//
//    .call{value}("") vs .transfer()
//    • .transfer() hard-caps forwarded gas at 2300 — not enough for smart-
//      contract wallets (multi-sigs, Safe, etc.) that need more gas on receipt
//    • .call{value}("") forwards all available gas and follows EIP-1559
//    • The return value MUST be checked: `(bool ok, ) = ...` then revert if !ok
//    • Always zero out state BEFORE the call (CEI pattern) to be safe even with
//      nonReentrant in place
//
//    NATSPEC
//    • /// comments produce ABI-level documentation consumed by tools like
//      Etherscan, Hardhat, and VS Code's Solidity plugin
//    • @notice — plain-language description for end users
//    • @dev    — technical notes for developers
//    • @param  — parameter documentation
//    • @return — return value documentation
//
//  This is the complete, production-ready contract.
//  ⚠️  The only remaining improvement for high-value lotteries is replacing the
//      pseudo-random seed with Chainlink VRF v2.5: https://docs.chain.link/vrf
// ─────────────────────────────────────────────────────────────────────────────

/// @title  Lottery – Decentralised weighted-ticket lottery
/// @notice Players buy tickets (0.001 ETH each). A random winner receives 92.5%
///         of the prize pool; the remainder goes to the contract owner.
///         Winnings are NOT pushed — recipients must call withdraw() to collect.
/// @dev    Randomness source: block.prevrandao + mixed block fields.
///         For high-value lotteries replace this with Chainlink VRF v2.5.
contract Lottery is Ownable, ReentrancyGuard {

    //----------Custom Errors------------
    error LotteryNotOpen();
    error LotteryExpired();
    error LotteryStillOngoing();
    error InsufficientFunds();
    error NothingToWithdraw();
    error NoTicketsIssued();
    error NotEnoughParticipants(uint256 current, uint256 required);
    error MaxTicketsPerAddressExceeded(uint256 requested, uint256 max);
    error TransferFailed();

    //----------Constants------------
    /// @notice Price of a single lottery ticket.
    uint256 public constant PRICE = 0.001 ether;

    /// @notice Share of the pool awarded to the winner (out of 1000 → 92.5%).
    uint256 public constant REDISTRIBUTED_PROPORTION = 925;

    /// @notice Maximum tickets any single address may hold per round.
    uint256 public constant MAX_TICKETS_PER_ADDRESS = 100;

    /// @notice Minimum distinct participants required before a winner can be drawn.
    uint256 public constant MIN_PARTICIPANTS = 2;

    //----------Variables------------
    /// @notice Tickets held by each address in the current round.
    mapping(address => uint256) public ticketHolders;

    /// @notice Ordered list of unique ticket-holding addresses this round.
    address payable[] public holders;

    /// @notice Address of the most recent winner.
    address public winner;

    /// @notice Total tickets issued in the current round.
    uint256 public ticketsIssued;

    /// @notice ETH (in wei) committed to the current round's prize pool.
    uint256 public contractBalance;

    /// @notice Timestamp at which the current round closes.
    uint256 public endTime;

    /// @notice Whether the current round is accepting ticket purchases.
    bool public isOpen;

    /// @notice Pull-payment ledger: amounts owed to winners and the owner.
    ///         Call withdraw() to claim.
    mapping(address => uint256) public pendingWithdrawals;

    //----------Events------------
    /// @notice Emitted when a new round opens.
    event LotteryOpened(uint256 endTime);

    /// @notice Emitted on each ticket purchase.
    /// @param refund ETH refunded because it didn't cover a full ticket.
    event TicketsBought(address indexed buyer, uint256 quantity, uint256 refund);

    /// @notice Emitted when a winner is selected and the pool is split.
    event WinnerPicked(address indexed winner, uint256 winnings, uint256 ownerFee);

    /// @notice Emitted after per-round state is cleared.
    event LotteryReset();

    /// @notice Emitted when a recipient withdraws their pending balance.
    event Withdrawn(address indexed recipient, uint256 amount);

    //----------Modifiers------------

    /// @dev Reverts if the lottery is not currently accepting purchases.
    modifier isOngoing() {
        if (!isOpen) revert LotteryNotOpen();
        if (block.timestamp >= endTime) revert LotteryExpired();
        _;
    }

    /// @dev Reverts if the lottery is still open and has not yet expired.
    modifier isClosed() {
        if (isOpen && block.timestamp < endTime) revert LotteryStillOngoing();
        _;
    }

    //----------Constructor------------

    /// @param initialOwner Address that will own the contract (receives the
    ///        owner's share of each prize pool).
    constructor(address initialOwner) Ownable(initialOwner) {
        // Start in a closed state — no purchases until openLottery() is called.
        endTime = block.timestamp - 1;
        isOpen  = false;
    }

    //----------Receive------------

    /// @dev Plain ETH transfers are treated as ticket purchases.
    receive() external payable {
        buyTickets();
    }

    //----------External / Public Functions------------

    /// @notice Purchase one or more tickets. Any ETH above a whole-ticket
    ///         amount is refunded immediately.
    /// @dev    nonReentrant protects the refund .call{value} below.
    function buyTickets() public payable isOngoing nonReentrant {
        if (msg.value < PRICE) revert InsufficientFunds();

        uint256 quantity = msg.value / PRICE;

        if (ticketHolders[msg.sender] + quantity > MAX_TICKETS_PER_ADDRESS) {
            revert MaxTicketsPerAddressExceeded(
                ticketHolders[msg.sender] + quantity,
                MAX_TICKETS_PER_ADDRESS
            );
        }

        if (ticketHolders[msg.sender] == 0) {
            holders.push(payable(msg.sender));
        }

        ticketHolders[msg.sender] += quantity;
        ticketsIssued              += quantity;
        uint256 cost                = quantity * PRICE;
        contractBalance            += cost;

        // Refund the exact remainder (CEI: state already updated above).
        // .call{value}("") forwards all gas — required for smart-contract wallets.
        uint256 refund = msg.value - cost;
        if (refund > 0) {
            (bool ok, ) = payable(msg.sender).call{value: refund}("");
            if (!ok) revert TransferFailed();
        }

        emit TicketsBought(msg.sender, quantity, refund);
    }

    /// @notice Open a new lottery round.
    /// @param  duration How many seconds the round should stay open.
    function openLottery(uint256 duration) external isClosed onlyOwner {
        _resetLottery();
        isOpen  = true;
        endTime = block.timestamp + duration;
        emit LotteryOpened(endTime);
    }

    /// @notice Pick a winner using on-chain pseudo-randomness and credit the
    ///         prize pool split to pendingWithdrawals.
    /// @return winningTicket The randomly selected ticket index (0-based).
    /// @dev    ⚠️  block.prevrandao is manipulable by validators.
    ///         For high-value lotteries use Chainlink VRF v2.5.
    function pickWinner()
        external
        isClosed
        onlyOwner
        nonReentrant
        returns (uint256 winningTicket)
    {
        if (ticketsIssued == 0) revert NoTicketsIssued();
        if (holders.length < MIN_PARTICIPANTS) {
            revert NotEnoughParticipants(holders.length, MIN_PARTICIPANTS);
        }

        // Pseudo-random draw — several fields mixed to widen the entropy surface.
        uint256 randNum = uint256(
            keccak256(
                abi.encodePacked(
                    block.prevrandao,
                    block.timestamp,
                    block.number,
                    holders.length,
                    ticketsIssued
                )
            )
        ) % ticketsIssued;

        // Weighted cumulative-sum walk to select winner proportional to tickets.
        address payable winnerAddress;
        uint256 cumsum;

        for (uint256 i; i < holders.length; ) {
            cumsum += ticketHolders[holders[i]];
            if (cumsum > randNum) {
                winnerAddress = holders[i];
                break;
            }
            unchecked { ++i; }
        }

        winner = winnerAddress;

        // CEI: compute and record Effects before any Interaction.
        uint256 winnerGain = (contractBalance * REDISTRIBUTED_PROPORTION) / 1000;
        uint256 ownerFee   = contractBalance - winnerGain;

        pendingWithdrawals[winnerAddress] += winnerGain;
        pendingWithdrawals[owner()]       += ownerFee;

        emit WinnerPicked(winnerAddress, winnerGain, ownerFee);
        _resetLottery();

        return randNum;
    }

    /// @notice Withdraw any ETH owed to the caller (winnings or owner fee).
    /// @dev    Pull-payment: recipients call this themselves rather than
    ///         receiving an automatic push transfer. This prevents a malicious
    ///         or reverting recipient from blocking everyone else's payout.
    function withdraw() external nonReentrant {
        if (pendingWithdrawals[msg.sender] == 0) revert NothingToWithdraw();

        // CEI: zero out BEFORE the .call to block reentrancy even without the guard.
        uint256 amount = pendingWithdrawals[msg.sender];
        pendingWithdrawals[msg.sender] = 0;

        (bool ok, ) = payable(msg.sender).call{value: amount}("");
        if (!ok) revert TransferFailed();

        emit Withdrawn(msg.sender, amount);
    }

    //----------View Functions------------

    /// @notice Returns the number of tickets held by `account` this round.
    function getTicketBalance(address account) external view returns (uint256) {
        return ticketHolders[account];
    }

    /// @notice Returns the number of unique participants in the current round.
    function getHoldersCount() external view returns (uint256) {
        return holders.length;
    }

    /// @notice Returns seconds remaining until the round closes, or 0 if closed.
    function getTimeRemaining() external view returns (uint256) {
        if (!isOpen || block.timestamp >= endTime) return 0;
        return endTime - block.timestamp;
    }

    //----------Internal Functions------------

    /// @dev Clears all per-round state. Called by openLottery() and after
    ///      pickWinner() has recorded pendingWithdrawals.
    function _resetLottery() internal {
        ticketsIssued   = 0;
        contractBalance = 0;
        endTime         = block.timestamp - 1;
        isOpen          = false;

        for (uint256 i; i < holders.length; ) {
            ticketHolders[holders[i]] = 0;
            unchecked { ++i; }
        }
        delete holders;

        emit LotteryReset();
    }
}
