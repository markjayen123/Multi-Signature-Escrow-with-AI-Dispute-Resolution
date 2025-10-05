import { describe, expect, it, beforeEach } from 'vitest';
import { Cl } from '@stacks/transactions';

const accounts = simnet.getAccounts();
const deployer = accounts.get('deployer')!;
const buyer = accounts.get('wallet_1')!;
const seller = accounts.get('wallet_2')!;
const arbiter = accounts.get('wallet_3')!;

describe('Multi-Signature Escrow with AI Dispute Resolution', () => {
  
  beforeEach(() => {
    simnet.setEpoch('3.0');
  });

  describe('Escrow Creation', () => {
    it('should create an escrow successfully', () => {
      const amount = 1000000; // 1 STX
      const requiredSigs = 2;
      const expiryBlocks = 144; // ~1 day
      const description = 'Test escrow for product delivery';

      const { result } = simnet.callPublicFn(
        'MultiSign-Escrow_DisputeResolution',
        'create-escrow',
        [
          Cl.principal(seller),
          Cl.principal(arbiter),
          Cl.uint(amount),
          Cl.uint(requiredSigs),
          Cl.uint(expiryBlocks),
          Cl.stringAscii(description),
        ],
        buyer
      );

      expect(result).toBeOk(Cl.uint(1));
    });

    it('should fail with invalid amount', () => {
      const { result } = simnet.callPublicFn(
        'MultiSign-Escrow_DisputeResolution',
        'create-escrow',
        [
          Cl.principal(seller),
          Cl.principal(arbiter),
          Cl.uint(0), // Invalid amount
          Cl.uint(2),
          Cl.uint(144),
          Cl.stringAscii('Test'),
        ],
        buyer
      );

      expect(result).toBeErr(Cl.uint(109)); // err-invalid-amount
    });
  });

  describe('Multi-Signature Completion', () => {
    it('should allow buyer and seller to sign and release funds', () => {
      const amount = 1000000;
      
      // Create escrow
      simnet.callPublicFn(
        'MultiSign-Escrow_DisputeResolution',
        'create-escrow',
        [
          Cl.principal(seller),
          Cl.principal(arbiter),
          Cl.uint(amount),
          Cl.uint(2),
          Cl.uint(144),
          Cl.stringAscii('Product delivery'),
        ],
        buyer
      );

      // Buyer signs
      const { result: buyerSign } = simnet.callPublicFn(
        'MultiSign-Escrow_DisputeResolution',
        'sign-completion',
        [Cl.uint(1)],
        buyer
      );
      expect(buyerSign).toBeOk(Cl.bool(true));

      // Seller signs (should trigger release)
      const { result: sellerSign } = simnet.callPublicFn(
        'MultiSign-Escrow_DisputeResolution',
        'sign-completion',
        [Cl.uint(1)],
        seller
      );
      expect(sellerSign).toBeOk(Cl.bool(true));

      // Check escrow status is completed
      const { result: escrowData } = simnet.callReadOnlyFn(
        'MultiSign-Escrow_DisputeResolution',
        'get-escrow',
        [Cl.uint(1)],
        buyer
      );
      
      expect(escrowData).toBeSome();
      const escrow = Cl.prettyPrint(escrowData);
      expect(escrow).toContain('status: u3'); // status-completed
    });

    it('should prevent double signing', () => {
      simnet.callPublicFn(
        'MultiSign-Escrow_DisputeResolution',
        'create-escrow',
        [
          Cl.principal(seller),
          Cl.principal(arbiter),
          Cl.uint(1000000),
          Cl.uint(2),
          Cl.uint(144),
          Cl.stringAscii('Test'),
        ],
        buyer
      );

      // Buyer signs first time
      simnet.callPublicFn(
        'MultiSign-Escrow_DisputeResolution',
        'sign-completion',
        [Cl.uint(1)],
        buyer
      );

      // Buyer tries to sign again
      const { result } = simnet.callPublicFn(
        'MultiSign-Escrow_DisputeResolution',
        'sign-completion',
        [Cl.uint(1)],
        buyer
      );

      expect(result).toBeErr(Cl.uint(105)); // err-already-signed
    });
  });

  describe('Dispute Resolution', () => {
    it('should allow buyer to initiate dispute', () => {
      simnet.callPublicFn(
        'MultiSign-Escrow_DisputeResolution',
        'create-escrow',
        [
          Cl.principal(seller),
          Cl.principal(arbiter),
          Cl.uint(1000000),
          Cl.uint(2),
          Cl.uint(144),
          Cl.stringAscii('Product delivery'),
        ],
        buyer
      );

      const { result } = simnet.callPublicFn(
        'MultiSign-Escrow_DisputeResolution',
        'initiate-dispute',
        [
          Cl.uint(1),
          Cl.stringAscii('Product not as described'),
        ],
        buyer
      );

      expect(result).toBeOk(Cl.bool(true));

      // Check dispute exists
      const { result: dispute } = simnet.callReadOnlyFn(
        'MultiSign-Escrow_DisputeResolution',
        'get-dispute',
        [Cl.uint(1)],
        buyer
      );

      expect(dispute).toBeSome();
    });

    it('should allow AI oracle to resolve dispute', () => {
      // Create escrow
      simnet.callPublicFn(
        'MultiSign-Escrow_DisputeResolution',
        'create-escrow',
        [
          Cl.principal(seller),
          Cl.principal(arbiter),
          Cl.uint(1000000),
          Cl.uint(2),
          Cl.uint(144),
          Cl.stringAscii('Product delivery'),
        ],
        buyer
      );

      // Initiate dispute
      simnet.callPublicFn(
        'MultiSign-Escrow_DisputeResolution',
        'initiate-dispute',
        [Cl.uint(1), Cl.stringAscii('Defective product')],
        buyer
      );

      // AI oracle resolves (70% to buyer, 30% to seller)
      const { result } = simnet.callPublicFn(
        'MultiSign-Escrow_DisputeResolution',
        'resolve-dispute',
        [Cl.uint(1), Cl.uint(70)],
        deployer // deployer is default AI oracle
      );

      expect(result).toBeOk(Cl.bool(true));

      // Check escrow is resolved
      const { result: escrowData } = simnet.callReadOnlyFn(
        'MultiSign-Escrow_DisputeResolution',
        'get-escrow',
        [Cl.uint(1)],
        buyer
      );

      expect(escrowData).toBeSome();
      const escrow = Cl.prettyPrint(escrowData);
      expect(escrow).toContain('status: u5'); // status-resolved
    });

    it('should fail if non-oracle tries to resolve', () => {
      simnet.callPublicFn(
        'MultiSign-Escrow_DisputeResolution',
        'create-escrow',
        [
          Cl.principal(seller),
          Cl.principal(arbiter),
          Cl.uint(1000000),
          Cl.uint(2),
          Cl.uint(144),
          Cl.stringAscii('Test'),
        ],
        buyer
      );

      simnet.callPublicFn(
        'MultiSign-Escrow_DisputeResolution',
        'initiate-dispute',
        [Cl.uint(1), Cl.stringAscii('Issue')],
        buyer
      );

      // Buyer tries to resolve (not oracle)
      const { result } = simnet.callPublicFn(
        'MultiSign-Escrow_DisputeResolution',
        'resolve-dispute',
        [Cl.uint(1), Cl.uint(50)],
        buyer
      );

      expect(result).toBeErr(Cl.uint(102)); // err-unauthorized
    });
  });

  describe('Expiry and Cancellation', () => {
    it('should cancel expired escrow and refund buyer', () => {
      // Create escrow with short expiry
      simnet.callPublicFn(
        'MultiSign-Escrow_DisputeResolution',
        'create-escrow',
        [
          Cl.principal(seller),
          Cl.principal(arbiter),
          Cl.uint(1000000),
          Cl.uint(2),
          Cl.uint(10), // Expires in 10 blocks
          Cl.stringAscii('Test'),
        ],
        buyer
      );

      // Mine blocks to expire the escrow
      simnet.mineEmptyBlocks(15);

      // Cancel expired escrow
      const { result } = simnet.callPublicFn(
        'MultiSign-Escrow_DisputeResolution',
        'cancel-expired-escrow',
        [Cl.uint(1)],
        buyer
      );

      expect(result).toBeOk(Cl.bool(true));

      // Check status is cancelled
      const { result: escrowData } = simnet.callReadOnlyFn(
        'MultiSign-Escrow_DisputeResolution',
        'get-escrow',
        [Cl.uint(1)],
        buyer
      );

      expect(escrowData).toBeSome();
      const escrow = Cl.prettyPrint(escrowData);
      expect(escrow).toContain('status: u6'); // status-cancelled
    });

    it('should fail to cancel non-expired escrow', () => {
      simnet.callPublicFn(
        'MultiSign-Escrow_DisputeResolution',
        'create-escrow',
        [
          Cl.principal(seller),
          Cl.principal(arbiter),
          Cl.uint(1000000),
          Cl.uint(2),
          Cl.uint(144),
          Cl.stringAscii('Test'),
        ],
        buyer
      );

      // Try to cancel immediately
      const { result } = simnet.callPublicFn(
        'MultiSign-Escrow_DisputeResolution',
        'cancel-expired-escrow',
        [Cl.uint(1)],
        buyer
      );

      expect(result).toBeErr(Cl.uint(111)); // err-not-expired
    });
  });

  describe('Admin Functions', () => {
    it('should allow owner to set AI oracle', () => {
      const newOracle = accounts.get('wallet_4')!;

      const { result } = simnet.callPublicFn(
        'MultiSign-Escrow_DisputeResolution',
        'set-ai-oracle',
        [Cl.principal(newOracle)],
        deployer
      );

      expect(result).toBeOk(Cl.bool(true));

      // Verify change
      const { result: oracle } = simnet.callReadOnlyFn(
        'MultiSign-Escrow_DisputeResolution',
        'get-ai-oracle',
        [],
        deployer
      );

      expect(oracle).toBePrincipal(newOracle);
    });

    it('should allow owner to set platform fee', () => {
      const { result } = simnet.callPublicFn(
        'MultiSign-Escrow_DisputeResolution',
        'set-platform-fee',
        [Cl.uint(300)], // 3%
        deployer
      );

      expect(result).toBeOk(Cl.bool(true));

      // Verify change
      const { result: fee } = simnet.callReadOnlyFn(
        'MultiSign-Escrow_DisputeResolution',
        'get-platform-fee',
        [],
        deployer
      );

      expect(fee).toBeUint(300);
    });

    it('should fail if non-owner tries to set fee', () => {
      const { result } = simnet.callPublicFn(
        'MultiSign-Escrow_DisputeResolution',
        'set-platform-fee',
        [Cl.uint(300)],
        buyer
      );

      expect(result).toBeErr(Cl.uint(100)); // err-owner-only
    });
  });
});