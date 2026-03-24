// SPDX-License-Identifier: GPL-3.0
pragma solidity ^0.8.31;

// ─────────────────────────────────────────────────────────────────────────────
//  Step 4 — Add events.
//
//  What you learn here:
//    • Events are stored in transaction logs — NOT in contract state.
//      They cost ~375 gas per log + 8 gas per non-indexed byte (much cheaper
//      than writing to storage).
//    • `indexed` parameters (up to 3 per event) are hashed into "topics",
//      making them filterable by off-chain tools (The Graph, ethers.js, etc.).
//    • Events can carry parameters that give rich context — e.g. TicketsBought
//      now reports the refund amount so the frontend can confirm it.
//    • Front-ends and indexers subscribe to events rather than polling state.
//
//  New events vs. the original:
//    • LotteryOpened  — signals a new round has started (useful for UX countdowns)
//    • TicketsBought  — now includes `refund` for full purchase transparency
//    • WinnerPicked   — renamed from AwardWinnings; splits winner gain vs owner fee
//    • LotteryReset   — unchanged
//    • Withdrawn      — new: tracks pull-payment claims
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
    event LotteryOpened(uint256 endTime);
    event TicketsBought(address indexed buyer, uint256 quantity, uint256 refund);
    event WinnerPicked(address indexed winner, uint256 winnings, uint256 ownerFee);
    event LotteryReset();
    event Withdrawn(address indexed recipient, uint256 amount);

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

        emit TicketsBought(msg.sender, quantity, refund);
    }

    function awardWinnings(address payable _winner) internal {
        uint256 winnerGain = (contractBalance * REDISTRIBUTED_PROPORTION) / 1000;

        pendingWithdrawals[_winner]  += winnerGain;

        emit WinnerPicked(_winner, winnerGain, 0);
        _resetLottery();
    }

    function withdraw() public {
        require(pendingWithdrawals[msg.sender] > 0, "Nothing to withdraw");

        uint256 amount = pendingWithdrawals[msg.sender];
        pendingWithdrawals[msg.sender] = 0;

        (bool ok, ) = payable(msg.sender).call{value: amount}("");
        require(ok, "Withdraw transfer failed");
        emit Withdrawn(msg.sender, amount);
    }

    function pickWinner() public returns (uint256 winningTicket) {
        require(!isOpen, "Lottery is not closed");
        require(block.timestamp >= endTime, "Lottery is on going");
        require(ticketsIssued > 0, "No tickets issued");
        require(holders.length >= MIN_PARTICIPANTS, "Not enough participants");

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

        emit LotteryReset();
    }

    function openLottery(uint256 duration) public {
        require(!isOpen, "Lottery is not closed");
        require(block.timestamp >= endTime, "Lottery is on going");
        _resetLottery();
        isOpen  = true;
        endTime = block.timestamp + duration;
        emit LotteryOpened(endTime);
    }

    function getTicketBalance(address account) public view returns (uint256) {
        return ticketHolders[account];
    }
}
