prompt --application/shared_components/security/authorizations/afh_notify_prefs_on
begin
--   Manifest
--     SECURITY SCHEME: AFH_NOTIFY_PREFS_ON
--   Manifest End
wwv_flow_imp.component_begin (
 p_version_yyyy_mm_dd=>'2024.11.30'
,p_release=>'24.2.0'
,p_default_workspace_id=>68393727750894466
,p_default_application_id=>108
,p_default_id_offset=>0
,p_default_owner=>'AFH'
);
wwv_flow_imp_shared.create_security_scheme(
 p_id=>wwv_flow_imp.id(72300000000000100)
,p_name=>'AFH_NOTIFY_PREFS_ON'
,p_scheme_type=>'NATIVE_FUNCTION_BODY'
,p_attribute_01=>'RETURN afh_security_pkg.is_authenticated AND afh_security_pkg.notify_prefs_enabled_yn = ''Y'';'
,p_error_message=>'This page is switched off in this Hub.'
,p_version_scn=>138972776
,p_caching=>'BY_USER_BY_PAGE_VIEW'
);
wwv_flow_imp.component_end;
end;
/
