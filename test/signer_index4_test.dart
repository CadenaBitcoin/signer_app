import 'package:dlc_wallet/dlc_wallet.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:signer/models/sigReqsByDlcIdsModel.dart';

// signer_index4 in the signing requests of sig-reqs-by-dlc-ids (Issue #2): the first child index
// (index4) of the signing key. A missing or null value means 0.

Map<String, dynamic> _inputReq({Object? index4, bool withIndex4 = true}) => {
      'input_index': 0,
      'signer_index': 7,
      if (withIndex4) 'signer_index4': index4,
      'signer_pubkey': '02aa',
      'sighash': 'bb',
      'sighash_type': 1,
    };

Map<String, dynamic> _cets({Object? index4, bool withIndex4 = true}) => {
      'num_digits': 2,
      'num_cets': 1,
      'digit_string_template': 'Outcome:e:{digit_index}:{digit_outcome}',
      'oracle_pubkey': '02cc',
      'signer_index': 7,
      if (withIndex4) 'signer_index4': index4,
      'signer_pubkey': '02aa',
      'nonces': 'n1 n2',
      'interval_wildcards': '1*',
      'sighashes': 'dd',
    };

void main() {
  group('InputReqs.signerIndex4', () {
    test('a missing field means 0', () {
      final req = InputReqs.fromJson(_inputReq(withIndex4: false));
      expect(req.signerIndex4, 0);
      expect(req.signerIndex, 7);
    });

    test('a null field means 0', () {
      expect(InputReqs.fromJson(_inputReq(index4: null)).signerIndex4, 0);
    });

    test('a given value is used', () {
      expect(InputReqs.fromJson(_inputReq(index4: 0)).signerIndex4, 0);
      expect(InputReqs.fromJson(_inputReq(index4: 1)).signerIndex4, 1);
    });

    test('a non-integer value is refused', () {
      expect(() => InputReqs.fromJson(_inputReq(index4: '1')), throwsA(isA<TypeError>()));
    });

    test('is written back by toJson', () {
      expect(InputReqs.fromJson(_inputReq(index4: 1)).toJson()['signer_index4'], 1);
    });

    test('of the funding and refund requests of a payload', () {
      final payload = Payload.fromJson({
        'funding': {
          'input_reqs': [_inputReq(index4: 1), _inputReq(withIndex4: false)],
          'tx': 'tx',
          'txid': 'txid',
        },
        'refund': {
          'input_reqs': [_inputReq(index4: 0)],
          'tx': 'tx',
          'txid': 'txid',
        },
      });
      expect(payload.funding!.inputReqs!.map((r) => r.signerIndex4), [1, 0]);
      expect(payload.refund!.inputReqs!.single.signerIndex4, 0);
    });
  });

  group('Cets.signerIndex4', () {
    test('a missing field means 0', () {
      expect(Cets.fromJson(_cets(withIndex4: false)).signerIndex4, 0);
    });

    test('a null field means 0', () {
      expect(Cets.fromJson(_cets(index4: null)).signerIndex4, 0);
    });

    test('a given value is used', () {
      final cets = Cets.fromJson(_cets(index4: 1));
      expect(cets.signerIndex4, 1);
      expect(cets.signerIndex, 7);
    });

    test('is written back by toJson', () {
      expect(Cets.fromJson(_cets(index4: 1)).toJson()['signer_index4'], 1);
    });
  });

  group('DlcWallet.checkChildIndex', () {
    test('accepts 0 to 2^31-1', () {
      for (final v in [0, 1, 2, maxChildIndex]) {
        expect(() => DlcWallet.checkChildIndex(v, 'index'), returnsNormally);
      }
    });

    test('refuses negative and hardened or wider values', () {
      for (final v in [-1, maxChildIndex + 1, 0xFFFFFFFF, 0x100000000]) {
        expect(() => DlcWallet.checkChildIndex(v, 'index'), throwsArgumentError);
      }
    });

    test('signHashEcdsa refuses an out-of-range index before any native call', () async {
      await expectLater(DlcWallet.signHashEcdsa('00', -1, 0, '02aa'), throwsArgumentError);
      await expectLater(DlcWallet.signHashEcdsa('00', 0, maxChildIndex + 1, '02aa'), throwsArgumentError);
    });

    test('the wallet-side functions refuse an out-of-range index before any native call', () async {
      await expectLater(DlcWallet.getPublicKey(-1, 0), throwsArgumentError);
      await expectLater(DlcWallet.getAddress(0, maxChildIndex + 1), throwsArgumentError);
      await expectLater(DlcWallet.signTransaction('00', maxChildIndex + 1, 0), throwsArgumentError);
    });

    test('createCetAdaptorSigs refuses an out-of-range index before any native call', () async {
      Future<List<String>> call(int index4, int index5) => DlcWallet.createCetAdaptorSigs(
            numDigits: 2,
            numCets: 1,
            digitStringTemplate: 'Outcome:e:{digit_index}:{digit_outcome}',
            oraclePublicKey: '02cc',
            signingKeyIndex4: index4,
            signingKeyIndex: index5,
            signingPublicKey: '02aa',
            nonces: ['n1', 'n2'],
            intervalWildcards: ['1*'],
            sighashes: ['dd'],
          );
      await expectLater(call(maxChildIndex + 1, 0), throwsArgumentError);
      await expectLater(call(0, -1), throwsArgumentError);
    });
  });
}
