prompt --application/shared_components/security/authorizations/afh_can_open_hub
begin
--   Manifest
--     SECURITY SCHEME: AFH_CAN_OPEN_HUB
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
 p_id=>wwv_flow_imp.id(72300000000000200)
,p_name=>'AFH_CAN_OPEN_HUB'
,p_scheme_type=>'NATIVE_FUNCTION_BODY'
,p_attribute_01=>'RETURN afh_security_pkg.hub_open;'
,p_error_message=>'The Feedback Hub is not open to you. Send feedback with the Feedback button in your application; you will get e-mail about it.'
,p_version_scn=>138972776
,p_caching=>'BY_USER_BY_PAGE_VIEW'
);
wwv_flow_imp.component_end;
end;
/
