// SPDX-License-Identifier: GPL-3.0
pragma solidity ^0.8.31;

// ─────────────────────────────────────────────────────────────────────────────
//  Step 5 — Add custom errors and modifiers.
//
//  What you learn here:
//    CUSTOM ERRORS (introduced in Solidity 0.8.4)
//    • Declared like function signatures: `error MyError(type param)`
//    • Used with `revert MyError(value)` instead of `require(cond, "string")`
//    • Why they're better than require strings:
//        – Cheaper to deploy: no string data stored in bytecode
//        – Cheaper to revert: ABI-encoded typed data, not a memory string
//        – Richer for callers: front-ends can decode parameters for precise messages
//          e.g. NotEnoughParticipants(1, 2) tells you exactly what's missing
//
//    MODIFIERS
//    • Encapsulate repeated pre-condition checks into a single named block
//    • `_` marks where the function body is injected
//    • isOngoing: round must be open AND not yet expired
//    • isClosed: simplified logic vs original — `isOpen && timestamp < endTime`
//      means "still running", so we revert on that condition only
//    • Access control modifier (onlyOwner) is added in step 6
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
    // Declared like function signatures — parameters give callers exact context.
    error LotteryNotOpen();
    error LotteryExpired();
    error LotteryStillOngoing();
    error InsufficientFunds();
    error NothingToWithdraw();
    error NoTicketsIssued();
    error NotEnoughParticipants(uint256 current, uint256 required);
    error MaxTicketsPerAddressExceeded(uint256 requested, uint256 max);

    //----------Events------------
    event LotteryOpened(uint256 endTime);
    event TicketsBought(address indexed buyer, uint256 quantity, uint256 refund);
    event WinnerPicked(address indexed winner, uint256 winnings, uint256 ownerFee);
    event LotteryReset();
    event Withdrawn(address indexed recipient, uint256 amount);

    //----------Modifiers------------

    // The round must be open AND the deadline must not have passed.
    modifier isOngoing() {
        if (!isOpen) revert LotteryNotOpen();
        if (block.timestamp >= endTime) revert LotteryExpired();
        _;
    }

    // Reverts only while the round is actively running.
    // Simplified from the original: `isOpen && timestamp < endTime` = "still running".
    modifier isClosed() {
        if (isOpen && block.timestamp < endTime) revert LotteryStillOngoing();
        _;
    }

    //----------Functions------------

    constructor() {
        endTime = block.timestamp - 1;
        isOpen  = false;
    }

    receive() external payable {
        buyTickets();
    }

    function buyTickets() public payable isOngoing {
        if (msg.value < PRICE) revert InsufficientFunds();

        uint256 quantity = msg.value / PRICE;

        // The error carries the actual vs. max values — much more useful than
        // a plain string for debugging or building front-end messages.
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
        if (pendingWithdrawals[msg.sender] == 0) revert NothingToWithdraw();

        uint256 amount = pendingWithdrawals[msg.sender];
        pendingWithdrawals[msg.sender] = 0;

        (bool ok, ) = payable(msg.sender).call{value: amount}("");
        require(ok, "Withdraw transfer failed");
        emit Withdrawn(msg.sender, amount);
    }

    function pickWinner() public isClosed returns (uint256 winningTicket) {
        if (ticketsIssued == 0) revert NoTicketsIssued();

        // The error carries current count and required minimum — clear for the caller.
        if (holders.length < MIN_PARTICIPANTS) {
            revert NotEnoughParticipants(holders.length, MIN_PARTICIPANTS);
        }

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

    function openLottery(uint256 duration) public isClosed {
        _resetLottery();
        isOpen  = true;
        endTime = block.timestamp + duration;
        emit LotteryOpened(endTime);
    }

    function getTicketBalance(address account) public view returns (uint256) {
        return ticketHolders[account];
    }
}
