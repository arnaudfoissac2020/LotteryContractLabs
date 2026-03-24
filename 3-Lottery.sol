// SPDX-License-Identifier: GPL-3.0
pragma solidity ^0.8.31;

// ─────────────────────────────────────────────────────────────────────────────
//  Step 3 — Add winner selection and prize distribution.
//
//  What you learn here:
//    • The pull-payment pattern: why we CREDIT pendingWithdrawals instead of
//      immediately pushing ETH to recipients.
//      Reason: if a recipient is a contract that reverts on ETH receipt, a push
//      transfer would permanently lock the prize pool. With pull-payments, one
//      bad actor can only block their own withdrawal — not everyone else's.
//    • The Checks-Effects-Interactions (CEI) pattern: always update state BEFORE
//      making external calls to prevent reentrancy exploits.
//    • Weighted cumulative-sum selection: scanning through holders and summing
//      tickets until the random number is "consumed" gives each participant a
//      win probability proportional to their ticket count.
//    • Widening the entropy surface of the pseudo-random seed with multiple
//      block fields (prevrandao, timestamp, number, holders.length, ticketsIssued).
//      ⚠️ This is still manipulable by validators. Use Chainlink VRF in production.
//    • MIN_PARTICIPANTS: requiring at least 2 unique participants to draw a winner.
//
//  Note: `isClosed` is used below but not yet defined — added in step 5.
//        `owner()` references Ownable — added in step 6.
// ─────────────────────────────────────────────────────────────────────────────

contract Lottery {

    //----------Constants------------
    uint256 public constant PRICE = 0.001 ether;
    uint256 public constant REDISTRIBUTED_PROPORTION = 925;
    uint256 public constant MAX_TICKETS_PER_ADDRESS = 100;
    uint256 public constant MIN_PARTICIPANTS = 2;

    //----------Variables------------
    mapping(address => uint256) public ticketHolders;
    address payable[] public holders;
    address public winner;
    uint256 public ticketsIssued;
    uint256 public contractBalance;
    uint256 public endTime;
    bool public isOpen;
    mapping(address => uint256) public pendingWithdrawals;

    //----------Custom Errors------------

    // We will add custom errors in step 5

    //----------Events------------

    // We will add events in step 4

    //----------Modifiers------------

    // We will add modifiers in step 5

    //----------Functions------------

    constructor() {
        endTime = block.timestamp - 1;
        isOpen  = false;
    }

    receive() external payable {
        buyTickets();
    }

   function buyTickets() public payable {
        // These two checks will be extracted into the reusable `isOngoing`
        // modifier in step 5. Writing them inline here first makes it clear
        // exactly what the modifier will encapsulate.
        require(isOpen, "Lottery is not open");
        require(block.timestamp < endTime, "Lottery has expired");
        require(msg.value >= PRICE, "Insufficient funds");

        uint256 quantity = msg.value / PRICE;

        // Cap tickets per address to ensure fairness and bound loop gas cost.
        require(
            ticketHolders[msg.sender] + quantity <= MAX_TICKETS_PER_ADDRESS,
            "Exceeds max tickets per address"
        );

        // Add the sender to holders only on their very first purchase this round.
        // We check == 0 BEFORE incrementing to avoid a subtle edge case where
        // someone who already holds tickets appears to have quantity == 0.
        if (ticketHolders[msg.sender] == 0) {
            holders.push(payable(msg.sender));
        }

        ticketHolders[msg.sender] += quantity;
        ticketsIssued              += quantity;
        uint256 cost                = quantity * PRICE;
        contractBalance            += cost;

        // Refund any ETH above a whole-ticket amount (remainder of integer division).
        // All state has already been updated above (CEI pattern), so a reentrant
        // call would simply re-enter buyTickets() and face the same checks.
        // nonReentrant will be added in step 6 for belt-and-braces protection.
        uint256 refund = msg.value - cost;
        if (refund > 0) {
            (bool ok, ) = payable(msg.sender).call{value: refund}("");
            require(ok, "Refund transfer failed");
        }
    }

    // Credits winner and owner in the pull-payment ledger.
    //
    // WHY pull-payment?
    // If we called _winner.transfer() here and _winner was a malicious contract
    // that always reverts, the lottery would be stuck forever. With pull-payments:
    //   1. We update state (Effects) — pendingWithdrawals entries
    //   2. The actual ETH transfer happens later in withdraw() when they ask for it
    //
    // This follows the Checks-Effects-Interactions (CEI) pattern:
    //   ✓ Checks   — done in pickWinner()
    //   ✓ Effects  — pendingWithdrawals updated here, _resetLottery() clears state
    //   ✓ Interactions — the actual .transfer() is deferred to withdraw()
    //
    // Note: owner() requires Ownable (step 6) — won't compile until then.
    function awardWinnings(address payable _winner) internal {
        uint256 winnerGain = (contractBalance * REDISTRIBUTED_PROPORTION) / 1000;

        // CEI: update state BEFORE any external interaction
        pendingWithdrawals[_winner]  += winnerGain;

        _resetLottery(); // clear round state once credits are recorded
    }

    // Winners and the owner call this to collect their funds.
    // Zeroing out BEFORE the transfer is critical — it prevents a reentrancy
    // attack where a malicious contract calls withdraw() again inside the transfer.
    function withdraw() public {
        require(pendingWithdrawals[msg.sender] > 0, "Nothing to withdraw");

        uint256 amount = pendingWithdrawals[msg.sender];
        pendingWithdrawals[msg.sender] = 0; // Effects before Interactions

        (bool ok, ) = payable(msg.sender).call{value: amount}("");
        require(ok, "Withdraw transfer failed");
    }

    // Selects a winner proportional to ticket count, then triggers payout.
    function pickWinner() public returns (uint256 winningTicket) {
        require(!isOpen, "Lottery is not closed");
        require(block.timestamp >= endTime, "Lottery is on going");
        require(ticketsIssued > 0, "No tickets issued");
        require(holders.length >= MIN_PARTICIPANTS, "Not enough participants");

        // Build a pseudo-random number between 0 and ticketsIssued - 1.
        // Multiple block fields are mixed to widen the entropy surface slightly.
        // ⚠️ Validators can influence prevrandao and timestamp — not truly random.
        //    Use Chainlink VRF v2.5 for production: https://docs.chain.link/vrf
        uint256 randNum = uint256(
            keccak256(
                abi.encodePacked(
                    block.prevrandao, // replaces deprecated block.difficulty in PoS
                    block.timestamp,
                    block.number,
                    holders.length,
                    ticketsIssued
                )
            )
        ) % ticketsIssued;

        // Weighted cumulative-sum walk:
        // Each holder "occupies" a contiguous range of ticket indices.
        // We accumulate ticket counts until we exceed randNum — that holder wins.
        // More tickets → wider range → higher probability of being selected.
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
        awardWinnings(winnerAddress);
        return randNum;
    }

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
    }

    function openLottery(uint256 duration) public {
        require(!isOpen, "Lottery is not closed");
        require(block.timestamp >= endTime, "Lottery is on going");
        _resetLottery();
        isOpen  = true;
        endTime = block.timestamp + duration;
    }

    function getTicketBalance(address account) public view returns (uint256) {
        return ticketHolders[account];
    }
}
