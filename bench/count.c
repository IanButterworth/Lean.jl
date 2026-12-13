#include "dr_api.h"
#include "drmgr.h"
#include "drreg.h"
#include "drx.h"
#include <string.h>
static app_pc start,end;
static uint64 ctr[2097152], other;
static void load(void *ctx,const module_data_t *m, bool loaded) {
    if (strstr(m->full_path,"/Lean/") && strstr(m->full_path,".so")) {
        start=m->start; end=m->end;
        dr_fprintf(STDERR,"Module %s\n",m->full_path);
    }
}
static void finish(void) {
  uint64 sum=0;
  for(int i=0; i<2097152;i++) if(ctr[i]){
    sum+=ctr[i];dr_fprintf(STDERR,"bc %d %llu\n",i,ctr[i]);
  }
  dr_fprintf(STDERR,"Total %llu Lean %llu Other %llu\n",sum+other,sum,other);
  drx_exit(); drreg_exit(); drmgr_exit();
}
static dr_emit_flags_t insert(void *ctx,void *tag,instrlist_t *bb,instr_t *inst,bool ft,bool trans,void *data) {
  if(!drmgr_is_first_instr(ctx,inst))return DR_EMIT_DEFAULT;
  app_pc pc=dr_fragment_app_pc(tag);
  uint64 *slot=pc>=start && pc<end && pc-start<2097152?ctr+(pc-start):&other;
  if(!drx_insert_counter_update(ctx,bb,inst,SPILL_SLOT_MAX+1,slot,drx_instrlist_size(bb),DRX_COUNTER_64BIT))dr_abort();
  return DR_EMIT_DEFAULT;
}
DR_EXPORT void dr_client_main(client_id_t id,int argc,const char *argv[]) {
  drreg_options_t o={sizeof(o),2,false};
  drmgr_init();drx_init();drreg_init(&o);dr_register_exit_event(finish);
  drmgr_register_module_load_event(load);
  drmgr_register_bb_instrumentation_event(NULL,insert,NULL);
}
