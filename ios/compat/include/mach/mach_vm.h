/*
 * SPDX-License-Identifier: BSD-2-Clause
 */

#pragma once

// The header of this name in the SDK of iOS is only an #error, but the functions are in the system library.

#include <mach/mach.h>

__BEGIN_DECLS

kern_return_t mach_vm_allocate(vm_map_t, mach_vm_address_t*, mach_vm_size_t, int flags);
kern_return_t mach_vm_deallocate(vm_map_t, mach_vm_address_t, mach_vm_size_t);
kern_return_t mach_vm_protect(vm_map_t, mach_vm_address_t, mach_vm_size_t, boolean_t set_maximum, vm_prot_t);
kern_return_t mach_vm_read_overwrite(vm_map_read_t, mach_vm_address_t, mach_vm_size_t, mach_vm_address_t data, mach_vm_size_t* out_size);
kern_return_t mach_vm_map(vm_map_t, mach_vm_address_t*, mach_vm_size_t, mach_vm_offset_t mask, int flags, mem_entry_name_port_t, memory_object_offset_t, boolean_t copy, vm_prot_t, vm_prot_t maximum, vm_inherit_t);
kern_return_t mach_vm_remap(vm_map_t, mach_vm_address_t*, mach_vm_size_t, mach_vm_offset_t mask, int flags, vm_map_read_t, mach_vm_address_t, boolean_t copy, vm_prot_t*, vm_prot_t* maximum, vm_inherit_t);
kern_return_t mach_vm_region(vm_map_read_t, mach_vm_address_t*, mach_vm_size_t*, vm_region_flavor_t, vm_region_info_t, mach_msg_type_number_t*, mach_port_t*);
kern_return_t mach_vm_region_recurse(vm_map_read_t, mach_vm_address_t*, mach_vm_size_t*, natural_t* depth, vm_region_recurse_info_t, mach_msg_type_number_t*);
kern_return_t mach_make_memory_entry_64(vm_map_t, memory_object_size_t*, memory_object_offset_t, vm_prot_t, mach_port_t*, mem_entry_name_port_t);

__END_DECLS
