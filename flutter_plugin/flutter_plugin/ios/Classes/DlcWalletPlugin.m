#import "DlcWalletPlugin.h"
#import "dlc_wallet_bridge.h"
#import <CommonCrypto/CommonCrypto.h>

// The version of the native library (dlcplazacryptlib, `version` in flutter_plugin/Cargo.toml) this plugin
// is written for. Calls into the library are refused unless it reports exactly this version: a library
// built from other source could silently use a different interface. Keep it equal to Cargo.toml and to
// expectedNativeLibVersion in lib/dlc_wallet.dart (tool/check_native_lib_version.sh checks this).
// Referencing lib_version_c also makes linking fail against a library older than the check.
static NSString *const kExpectedNativeLibVersion = @"3.0.0";

@implementation DlcWalletPlugin

+ (void)registerWithRegistrar:(NSObject<FlutterPluginRegistrar>*)registrar {
  FlutterMethodChannel* channel = [FlutterMethodChannel
      methodChannelWithName:@"dlc_wallet"
      binaryMessenger:[registrar messenger]];
  DlcWalletPlugin* instance = [[DlcWalletPlugin alloc] init];
  [registrar addMethodCallDelegate:instance channel:channel];
}

// Return nil if the linked library has the expected version, otherwise the error to report.
+ (FlutterError *)nativeLibVersionError {
  const char *versionCStr = lib_version_c();
  NSString *version = versionCStr ? [NSString stringWithUTF8String:versionCStr] : nil;
  if (version != nil && [version isEqualToString:kExpectedNativeLibVersion]) {
    return nil;
  }
  return [FlutterError errorWithCode:@"NATIVE_LIB_VERSION"
                             message:[NSString stringWithFormat:@"Native library version %@ does not match the expected %@",
                                      version ?: @"(none)", kExpectedNativeLibVersion]
                             details:nil];
}

// The largest child index the native library accepts (non-hardened, below 2^31); a larger one makes
// it abort. Same limit as maxChildIndex in lib/dlc_wallet.dart.
static const uint32_t kMaxChildIndex = 0x7FFFFFFF;

// YES if value is an integer NSNumber between 0 and kMaxChildIndex.
static BOOL isValidChildIndex(id value) {
  if (![value isKindOfClass:[NSNumber class]]) {
    return NO;
  }
  long long v = [(NSNumber *)value longLongValue];
  return v >= 0 && v <= kMaxChildIndex;
}

- (void)handleMethodCall:(FlutterMethodCall*)call result:(FlutterResult)result {
  if ([@"getPlatformVersion" isEqualToString:call.method]) {
    result([@"iOS " stringByAppendingString:[[UIDevice currentDevice] systemVersion]]);
    return;
  }
  // Every other method calls into the native library: refuse a library of another version.
  FlutterError *versionError = [DlcWalletPlugin nativeLibVersionError];
  if (versionError != nil) {
    result(versionError);
    return;
  }
  if ([@"signHashEcdsa" isEqualToString:call.method]) {
    [self handleSignHashEcdsa:call result:result];
  } else if ([@"createCetAdaptorSigs" isEqualToString:call.method]) {
    [self handleCreateCetAdaptorSigs:call result:result];
  } else if ([@"initWithEntropy" isEqualToString:call.method]) {
    [self handleInitWithEntropy:call result:result];
  } else {
    result(FlutterMethodNotImplemented);
  }
}

- (void)handleSignHashEcdsa:(FlutterMethodCall*)call result:(FlutterResult)result {
  NSDictionary *args = call.arguments;
  NSString *hash = args[@"hash"];
  NSNumber *signerIndex4 = args[@"signerIndex4"];
  NSNumber *signerIndex = args[@"signerIndex"];
  NSString *signerPubkey = args[@"signerPubkey"];
  
  if (!hash || !signerIndex4 || !signerIndex || !signerPubkey) {
    result([FlutterError errorWithCode:@"INVALID_ARGUMENTS"
                              message:@"Missing required parameters"
                              details:nil]);
    return;
  }
  if (!isValidChildIndex(signerIndex4) || !isValidChildIndex(signerIndex)) {
    result([FlutterError errorWithCode:@"INVALID_ARGUMENTS"
                              message:@"Signer index out of range"
                              details:nil]);
    return;
  }
  
  NSLog(@"iOS: Signing hash: %@ with index: %@/%@, pubkey: %@", hash, signerIndex4, signerIndex, signerPubkey);
  
  // Use the native Rust library
  const char *hashCStr = [hash UTF8String];
  const char *signerPubkeyCStr = [signerPubkey UTF8String];
  uint32_t signerIndex4U32 = [signerIndex4 unsignedIntValue];
  uint32_t signerIndexU32 = [signerIndex unsignedIntValue];
  
  char *signatureCStr = sign_hash_ecdsa_c(hashCStr, signerIndex4U32, signerIndexU32, signerPubkeyCStr);
  
  if (signatureCStr == NULL) {
    result([FlutterError errorWithCode:@"SIGNATURE_ERROR"
                              message:@"Failed to sign hash with native library"
                              details:nil]);
    return;
  }
  
  NSString *signature = [NSString stringWithUTF8String:signatureCStr];
  free_cstring(signatureCStr);
  
  NSLog(@"iOS: Generated signature: %@", signature);
  result(signature);
}

- (void)handleCreateCetAdaptorSigs:(FlutterMethodCall*)call result:(FlutterResult)result {
  NSDictionary *args = call.arguments;
  NSNumber *numDigits = args[@"numDigits"];
  NSNumber *numCets = args[@"numCets"];
  NSString *digitStringTemplate = args[@"digitStringTemplate"];
  NSString *oraclePublicKey = args[@"oraclePublicKey"];
  NSNumber *signingKeyIndex4 = args[@"signingKeyIndex4"];
  NSNumber *signingKeyIndex = args[@"signingKeyIndex"];
  NSString *signingPublicKey = args[@"signingPublicKey"];
  NSArray *nonces = args[@"nonces"];
  NSArray *intervalWildcards = args[@"intervalWildcards"];
  NSArray *sighashes = args[@"sighashes"];
  
  if (!numDigits || !numCets || !digitStringTemplate || !oraclePublicKey || 
      !signingKeyIndex4 || !signingKeyIndex || !signingPublicKey || !nonces || !intervalWildcards || !sighashes) {
    result([FlutterError errorWithCode:@"INVALID_ARGUMENTS"
                              message:@"Missing required parameters"
                              details:nil]);
    return;
  }
  if (!isValidChildIndex(signingKeyIndex4) || !isValidChildIndex(signingKeyIndex)) {
    result([FlutterError errorWithCode:@"INVALID_ARGUMENTS"
                              message:@"Signing key index out of range"
                              details:nil]);
    return;
  }
  
  // For now, return mock CET adaptor signatures for iOS
  // TODO: Replace with actual Rust FFI calls after building the library
  NSLog(@"iOS: Creating CET adaptor signatures - digits: %@, cets: %@, template: %@", 
        numDigits, numCets, digitStringTemplate);
  NSLog(@"iOS: CET Parameters:");
  NSLog(@"  numDigits: %@, numCets: %@", numDigits, numCets);
  NSLog(@"  digitStringTemplate: %@", digitStringTemplate);
  NSLog(@"  oraclePublicKey: %@", oraclePublicKey);
  NSLog(@"  signingKeyIndex: %@/%@, signingPublicKey: %@", signingKeyIndex4, signingKeyIndex, signingPublicKey);
  NSLog(@"  nonces: %@", nonces);
  NSLog(@"  intervalWildcards: %@", intervalWildcards);
  NSLog(@"  sighashes: %@", sighashes);
  
  // Use the native Rust library
  const char *digitStringTemplateCStr = [digitStringTemplate UTF8String];
  const char *oraclePublicKeyCStr = [oraclePublicKey UTF8String];
  const char *signingPublicKeyCStr = [signingPublicKey UTF8String];
  const char *noncesCStr = [[nonces componentsJoinedByString:@" "] UTF8String];
  const char *intervalWildcardsCStr = [[intervalWildcards componentsJoinedByString:@" "] UTF8String];
  const char *sighashesCStr = [[sighashes componentsJoinedByString:@" "] UTF8String];
  
  uint8_t numDigitsU8 = [numDigits unsignedCharValue];
  uint32_t numCetsU32 = [numCets unsignedIntValue];
  uint32_t signingKeyIndex4U32 = [signingKeyIndex4 unsignedIntValue];
  uint32_t signingKeyIndexU32 = [signingKeyIndex unsignedIntValue];
  
  char *signaturesCStr = create_cet_adaptor_sigs_c(
    numDigitsU8, numCetsU32, digitStringTemplateCStr, oraclePublicKeyCStr,
    signingKeyIndex4U32, signingKeyIndexU32, signingPublicKeyCStr, noncesCStr, intervalWildcardsCStr, sighashesCStr
  );
  
  if (signaturesCStr == NULL) {
    result([FlutterError errorWithCode:@"SIGNATURE_ERROR"
                              message:@"Failed to create CET adaptor signatures with native library"
                              details:nil]);
    return;
  }
  
  NSString *signaturesStr = [NSString stringWithUTF8String:signaturesCStr];
  free_cstring(signaturesCStr);
  
  NSLog(@"iOS: Raw signatures string: %@", signaturesStr);
  
  // Parse the space-separated signatures
  NSArray *signatures = [signaturesStr componentsSeparatedByString:@" "];
  
  NSLog(@"iOS: Parsed %lu signatures", (unsigned long)signatures.count);
  
  result(signatures);
}

- (void)handleInitWithEntropy:(FlutterMethodCall*)call result:(FlutterResult)result {
  NSDictionary *args = call.arguments;
  NSString *entropy = args[@"entropy"];
  NSString *network = args[@"network"];
  
  if (!entropy || !network) {
    result([FlutterError errorWithCode:@"INVALID_ARGUMENTS"
                              message:@"Missing entropy or network parameter"
                              details:nil]);
    return;
  }
  
  // Use the native Rust library
  const char *entropyCStr = [entropy UTF8String];
  const char *networkCStr = [network UTF8String];
  
  char *xpubCStr = init_with_entropy_c(entropyCStr, networkCStr);
  
  if (xpubCStr == NULL) {
    result([FlutterError errorWithCode:@"INIT_ERROR"
                              message:@"Failed to initialize with native library"
                              details:nil]);
    return;
  }
  
  NSString *xpub = [NSString stringWithUTF8String:xpubCStr];
  free_cstring(xpubCStr);
  
  NSLog(@"iOS: Generated XPUB: %@", xpub);
  result(xpub);
}

@end
