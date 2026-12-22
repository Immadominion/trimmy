\set ON_ERROR_STOP on
-- Migration 0041: wallet sign-in sessions and wallet account identities.
BEGIN;
SET LOCAL ROLE trimmy_practice_runtime;
DO $$
DECLARE wallet text:='7YttLkHDoNj9wyDur5pM1ejNaAvT9X4eqaYcHQqtj2G5'; app text:='trimmy-sql-test-app'; ends_at timestamptz; found record;
 account uuid; hash text; first_hash text:=repeat('a',64);
BEGIN
 ends_at:=trimmy.wallet_session_open(first_hash,app,wallet,repeat('1',32));
 IF ends_at IS NULL OR ends_at>clock_timestamp()+interval '30 days' THEN RAISE EXCEPTION 'session did not open for at most 30 days'; END IF;
 IF trimmy.wallet_session_open(repeat('b',64),app,wallet,repeat('1',32)) IS NOT NULL THEN RAISE EXCEPTION 'a used message opened a second session'; END IF;
 SELECT * INTO found FROM trimmy.wallet_session_find(first_hash);
 IF found.wallet_address IS DISTINCT FROM wallet OR found.app_id IS DISTINCT FROM app THEN RAISE EXCEPTION 'session names the wrong wallet'; END IF;
 IF EXISTS(SELECT 1 FROM trimmy.wallet_session_find(repeat('b',64))) THEN RAISE EXCEPTION 'unknown credential found a session'; END IF;
 BEGIN
  PERFORM trimmy.wallet_session_open(repeat('c',64),app,'not-a-wallet',repeat('2',32));RAISE EXCEPTION 'invalid address accepted';
 EXCEPTION WHEN check_violation THEN NULL; END;
 -- The eleventh open session ends the oldest one.
 FOR n IN 1..10 LOOP
  hash:=lpad(to_hex(n),64,'0');
  IF trimmy.wallet_session_open(hash,app,wallet,lpad(to_hex(n+100),32,'0')) IS NULL THEN RAISE EXCEPTION 'session % did not open',n; END IF;
 END LOOP;
 IF EXISTS(SELECT 1 FROM trimmy.wallet_session_find(first_hash)) THEN RAISE EXCEPTION 'more than ten sessions stayed open'; END IF;
 IF NOT EXISTS(SELECT 1 FROM trimmy.wallet_session_find(hash)) THEN RAISE EXCEPTION 'the newest session is not open'; END IF;
 IF NOT trimmy.wallet_session_close(hash) OR trimmy.wallet_session_close(hash) THEN RAISE EXCEPTION 'sign-out is not single'; END IF;
 IF EXISTS(SELECT 1 FROM trimmy.wallet_session_find(hash)) THEN RAISE EXCEPTION 'a closed session still works'; END IF;
 -- A wallet is an account identity of its own, apart from every provider user.
 IF trimmy.practice_find_account(app,'solana:'||wallet) IS NOT NULL THEN RAISE EXCEPTION 'account exists before sign-in'; END IF;
 account:=trimmy.practice_provision_account(app,'solana:'||wallet);
 IF account IS NULL OR trimmy.practice_find_account(app,'solana:'||wallet)<>account OR trimmy.practice_provision_account(app,'solana:'||wallet)<>account
  THEN RAISE EXCEPTION 'wallet account is not stable'; END IF;
 IF trimmy.practice_provision_account(app,'did:privy:sqlWalletNeighbour')=account THEN RAISE EXCEPTION 'provider user shares a wallet account'; END IF;
 BEGIN
  PERFORM trimmy.practice_provision_account(app,wallet);RAISE EXCEPTION 'a bare address is not an identity';
 EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
 BEGIN
  PERFORM 1 FROM trimmy.wallet_sessions;RAISE EXCEPTION 'runtime can read the session table';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END; $$;
RESET ROLE;
DO $$
BEGIN
 IF (SELECT provider FROM trimmy.practice_auth_identities WHERE subject LIKE 'solana:%')<>'wallet' THEN RAISE EXCEPTION 'provider not recorded'; END IF;
 BEGIN
  UPDATE trimmy.practice_auth_identities SET provider='privy' WHERE subject LIKE 'solana:%';RAISE EXCEPTION 'mismatched provider stored';
 EXCEPTION WHEN check_violation THEN NULL; END;
 UPDATE trimmy.wallet_sessions SET created_at=created_at-interval '31 days',expires_at=expires_at-interval '31 days',revoked_at=NULL
  WHERE credential_hash=lpad(to_hex(9),64,'0');
 IF EXISTS(SELECT 1 FROM trimmy.wallet_session_find(lpad(to_hex(9),64,'0'))) THEN RAISE EXCEPTION 'an expired session still works'; END IF;
END; $$;
ROLLBACK;
